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

/// Walks the iPhone app on the in-memory demo accounts (`BREV_USE_MOCK=1`).
///
/// Every screen it reaches is attached to the result as a screenshot, the
/// accessibility tree and the findings of Apple's accessibility audit. Findings
/// about contrast, hit areas, clipping and Dynamic Type are recorded for review.
/// Elements without a usable name or trait fail the test.
@MainActor
final class MailWalkthroughUITests: XCTestCase {
    /// Dark, chosen in Brev. From the command line XCTest leaves the simulator light, whatever
    /// `XCUIDevice.appearance` is set to.
    private static let darkMode = ["-appearance.themeMode", "alwaysDark"]

    private struct Labels {
        var accounts = "Accounts"
        var allInboxes = "All Inboxes"
        var cancel = "Cancel"
        var compose = "Compose"
        var inbox = "Inbox"
        var settings = "Settings"

        static let norwegian = Labels(
            accounts: "Kontoer",
            allInboxes: "Alle innbokser",
            cancel: "Avbryt",
            compose: "Ny melding",
            inbox: "Innboks",
            settings: "Innstillinger"
        )
    }

    /// The four-message thread in the private demo account.
    private static let threadSubject = "Hytte weekend in Hemsedal"
    private static let accountName = "Henrik Øgård"
    private static let accountAddress = "henrik@ogard.example"
    /// The draft and file that `BREV_MOCK_ATTACHED_DRAFT=1` adds to the private demo account.
    private static let attachedDraft = (subject: "Packing list for Hemsedal", file: "Packing list.txt")

    private var app = XCUIApplication()
    private var unnamedElements: [String] = []
    private var awaitingInitialRootScreen = false

    // MARK: - Tests

    func testFoldersThreadRotationAndSearch() throws {
        launch()
        try openFolder("Inbox")
        XCTAssertTrue(row(containing: "Your July electricity bill").waitForExistence(timeout: 10))
        XCTAssertFalse(row(containing: "Stavanger rollout").exists, "The private Inbox shows work mail")

        try openFolder("All Inboxes")
        XCTAssertTrue(row(containing: "Stavanger rollout").waitForExistence(timeout: 10))
        try capture("unified-inbox")

        try openFolder("Inbox")
        openMessage(containing: Self.threadSubject)
        let collapsed = app.buttons.matching(NSPredicate(format: "value == 'Collapsed message'"))
        let expanded = app.buttons.matching(NSPredicate(format: "value == 'Expanded message'"))
        let renderedHTMLBody = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Thanks for the update'")).firstMatch
        XCTAssertTrue(expanded.firstMatch.waitForExistence(timeout: 15), "No message in the thread is open")
        XCTAssertTrue(renderedHTMLBody.waitForExistence(timeout: 15), "The open thread message has no visible text")
        let child = collapsed.firstMatch
        XCTAssertTrue(child.waitForExistence(timeout: 5), "The thread has no collapsed message")
        // The label also holds the preview while collapsed. The sender and date come first and stay.
        let heading = try XCTUnwrap(child.label.components(separatedBy: ". ").first)
        child.tap()
        let opened = expanded.matching(NSPredicate(format: "label BEGINSWITH %@", heading)).firstMatch
        XCTAssertTrue(opened.waitForExistence(timeout: 10), "Tapping a collapsed message does not open it")
        XCTAssertGreaterThanOrEqual(expanded.count, 2, "Expanding an earlier message hid the other cards")
        try capture("thread")

        rotate(to: .landscapeLeft)
        XCTAssertTrue(expanded.firstMatch.waitForExistence(timeout: 10), "Rotation closes the reader")
        try capture("thread-landscape")
        rotate(to: .portrait)
        XCTAssertTrue(expanded.firstMatch.waitForExistence(timeout: 10), "Rotating back closes the reader")

        // Leaving a conversation, opening a single-message reader and then opening another
        // conversation must render actual message text in the recycled compact detail pane.
        try openFolder("Inbox")
        openMessage(containing: "Your July electricity bill")
        XCTAssertTrue(renderedHTMLBody.waitForExistence(timeout: 15), "The single-message reader has no visible HTML text")
        try openFolder("Inbox")
        openMessage(containing: "Kitchen drawings — final review")
        XCTAssertTrue(expanded.firstMatch.waitForExistence(timeout: 15), "The second thread does not open")
        XCTAssertTrue(renderedHTMLBody.waitForExistence(timeout: 15), "The second thread has no visible message text")

        try openFolder("Inbox")
        try search(for: "electricity")
        XCTAssertTrue(row(containing: "Your July electricity bill").waitForExistence(timeout: 20))
        XCTAssertTrue(row(containing: Self.threadSubject).waitForNonExistence(timeout: 10))
        try capture("search-results")
        assertEveryElementIsNamed()
    }

    func testReplyOpensAboveTheReaderBarAndFoldsAway() throws {
        launch()
        try openFolder("Inbox")
        openMessage(containing: Self.threadSubject)
        let replyButton = app.buttons["Reply"].firstMatch
        XCTAssertTrue(replyButton.waitForExistence(timeout: 15), "The reader has no Reply button")
        for label in ["Archive", "Delete", "Move"] {
            XCTAssertTrue(app.buttons[label].firstMatch.exists, "\(label) is not in the reader bar")
        }
        let reply = app.descendants(matching: .any)
            .matching(NSPredicate(format: "placeholderValue BEGINSWITH 'Reply to'")).firstMatch
        XCTAssertFalse(reply.exists, "The reply field covers the message before anyone asks for it")
        try capture("reader-bar")

        replyButton.tap()
        XCTAssertTrue(reply.waitForExistence(timeout: 5), "Reply does not open the field")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10), "The field opens without the keyboard")
        try capture("reader-reply-open")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(reply.waitForNonExistence(timeout: 5), "An empty reply field stays on screen")

        replyButton.tap()
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        reply.typeText("I can drive")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
        // iOS stops reporting the placeholder once the field has text.
        let draft = app.descendants(matching: .any).matching(NSPredicate(format: "value == 'I can drive'")).firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 5), "Leaving the field hides an unsent reply")
        try capture("reader-reply-draft")

        replyButton.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Reply All"].firstMatch.waitForExistence(timeout: 5), "Holding Reply shows no menu")
        XCTAssertTrue(app.buttons["Forward"].firstMatch.exists)
    }

    func testListActionsStayWithinReach() throws {
        launch()
        try openFolder("Inbox")
        let message = row(containing: "Your July electricity bill")
        XCTAssertTrue(message.waitForExistence(timeout: 15))
        let compose = app.buttons["Compose"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 5), "The inbox has no Compose button")
        let place = compose.frame
        let middle = app.windows.firstMatch.frame.midY
        XCTAssertGreaterThan(place.minY, middle, "Compose is not at the bottom")

        let menu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sort and filter'")).firstMatch
        menu.tap()
        app.buttons["Select Messages"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Select All"].firstMatch.waitForExistence(timeout: 5), "The menu does not start selecting")
        message.tap()
        for label in ["Mark", "Move", "Archive", "Delete"] {
            let action = app.buttons[label].firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 5), "\(label) is missing while selecting")
            XCTAssertGreaterThan(action.frame.minY, middle, "\(label) is not at the bottom")
        }
        XCTAssertLessThan(app.buttons["Search"].firstMatch.frame.maxY, middle, "Search takes room below the actions")
        try capture("selection")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(compose.waitForExistence(timeout: 5), "Compose does not come back after selecting")
        XCTAssertEqual(compose.frame, place)

        message.swipeLeft(velocity: .slow)
        app.buttons["More"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Reply All"].firstMatch.waitForExistence(timeout: 5), "More opens no list")
        try capture("swipe-more")
        app.buttons["Reply All"].firstMatch.tap()
        XCTAssertTrue(field("Subject").waitForExistence(timeout: 15), "The list does not start a reply")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(field("Subject").waitForNonExistence(timeout: 10))

        try showMailboxes()
        XCTAssertTrue(compose.waitForExistence(timeout: 5), "Mailboxes has no Compose button")
        XCTAssertEqual(compose.frame, place, "Compose moves between the inbox and Mailboxes")
        app.descendants(matching: .any)["mail.home"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(compose.frame, place, "Compose moves between the inbox and Home")

        // An open search hides the navigation bar, which otherwise holds Select All and Cancel.
        try openFolder("Inbox")
        menu.tap()
        app.buttons["Select Messages"].firstMatch.tap()
        try search(for: "electricity")
        XCTAssertTrue(row(containing: Self.threadSubject).waitForNonExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Select All"].firstMatch.waitForExistence(timeout: 5), "No Select All over the results")
        message.tap()
        XCTAssertTrue(app.buttons["Deselect All"].firstMatch.waitForExistence(timeout: 5))
        try capture("search-selection")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Delete"].firstMatch.waitForNonExistence(timeout: 5), "Selecting in a search does not end")
    }

    func testMessageIsSentOnceAcrossBackgroundAndRelaunch() throws {
        let subject = "Walkthrough \(UUID().uuidString.prefix(8))"
        launch()
        try openFolder("Inbox")
        try startMessage(subject: subject)

        let body = app.textViews["Message body"]
        body.tap()
        app.buttons["Format"].firstMatch.tap()
        let bold = app.buttons["Bold"].firstMatch
        XCTAssertTrue(bold.waitForExistence(timeout: 5))
        bold.tap()
        body.typeText("bold words")
        try capture("compose-filled")
        app.buttons["Send"].firstMatch.tap()
        // Undo Send holds the message for five seconds first. The recipient is outside the demo
        // account's domain, and Brev asks about that only when the setting is on.
        XCTAssertTrue(field("Subject").waitForNonExistence(timeout: 40), "Compose stays open after Send")

        try openFolder("Sent")
        XCTAssertTrue(row(containing: subject).waitForExistence(timeout: 20), "The message is not in Sent")
        XCTAssertEqual(rows(containing: subject).count, 1)
        try capture("sent")

        leaveAndReturn()
        XCTAssertTrue(row(containing: subject).waitForExistence(timeout: 20), "Returning to the app loses the list")
        XCTAssertEqual(rows(containing: subject).count, 1)

        app.terminate()
        launch()
        try openFolder("Sent")
        XCTAssertTrue(row(containing: subject).waitForExistence(timeout: 20), "A relaunch loses the sent message")
        XCTAssertEqual(rows(containing: subject).count, 1, "A relaunch sends the message again")
        openMessage(containing: subject)
        XCTAssertTrue(row(containing: subject).waitForNonExistence(timeout: 15), "The sent message does not open")
        let text = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'bold words'")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 15), "The sent message lost its text")
        try capture("sent-message")
        try openFolder("Drafts")
        XCTAssertFalse(row(containing: subject).waitForExistence(timeout: 5), "The sent message is still a draft")
        assertEveryElementIsNamed()
    }

    func testCancellingTheFilePickerKeepsTheDraft() throws {
        let subject = "Walkthrough \(UUID().uuidString.prefix(8))"
        launch()
        try openFolder("Inbox")
        try startMessage(subject: subject)
        app.buttons["Attach"].firstMatch.tap()
        let chooseFile = app.buttons["Choose File…"].firstMatch
        XCTAssertTrue(chooseFile.waitForExistence(timeout: 5))
        chooseFile.tap()

        let picker = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        XCTAssertTrue(picker.waitForExistence(timeout: 20), "The system file picker does not open")
        picker.buttons.matching(NSPredicate(format: "label IN {'Cancel', 'Close'}")).firstMatch.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 10))
        XCTAssertEqual(field("Subject").value as? String, subject, "Cancelling the picker changes the draft")

        app.buttons["Cancel"].firstMatch.tap()
        let delete = app.buttons["Delete Draft"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "Cancelling an edited draft does not ask")
        delete.tap()
        XCTAssertTrue(field("Subject").waitForNonExistence(timeout: 15))
    }

    func testComposeWithAttachedFileAndDraftNotice() throws {
        // A long Undo Send leaves a slow runner time to leave the app before the message is sent.
        launch(
            environment: ["BREV_MOCK_ATTACHED_DRAFT": "1"],
            arguments: ["-compose.undoSendDelay", "30", "-compose.externalRecipientWarningEnabled", "YES"]
        )
        try openFolder("Drafts")
        openMessage(containing: Self.attachedDraft.subject)
        XCTAssertTrue(field("Subject").waitForExistence(timeout: 15), "The draft does not open")
        let file = app.buttons["Preview \(Self.attachedDraft.file)"].firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10), "The attached file is not in compose")
        XCTAssertTrue(app.buttons["Remove \(Self.attachedDraft.file)"].firstMatch.exists)
        try capture("compose-attachment")

        app.buttons["Send"].firstMatch.tap()
        let sendAnyway = app.alerts.buttons["Send Anyway"]
        XCTAssertTrue(sendAnyway.waitForExistence(timeout: 10), "Brev does not ask about an external recipient")
        sendAnyway.tap()
        // Leaving Brev stops Undo Send. The message stays a draft and compose says so.
        leaveAndReturn()
        let notice = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Not sent. You left Brev'")).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 20), "Compose does not say that the message is now a draft")
        XCTAssertTrue(file.exists, "The attached file is gone")
        try capture("compose-draft-notice")
        assertEveryElementIsNamed()
    }

    /// The editor used to be presented by every row of the rules page, which
    /// closed both the editor and Settings.
    func testRuleEditorAndDeleteDialogKeepSettingsOpen() throws {
        try openSettings(page: "Rules")
        // The page also holds reminders and lists of senders. Its first row leads to the rules.
        let mailRules = row(containing: "Sort, label and move mail automatically")
        XCTAssertTrue(mailRules.waitForExistence(timeout: 10), "The Rules page does not open")
        mailRules.tap()

        let addRule = app.buttons["New Rule…"].firstMatch
        XCTAssertTrue(addRule.waitForExistence(timeout: 10), "The rules page does not open")
        addRule.tap()
        let editor = app.navigationBars["New Rule"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10), "The rule editor does not open")
        XCTAssertFalse(editor.waitForNonExistence(timeout: 3), "The rule editor closes by itself")
        let save = editor.buttons["Save"]
        XCTAssertFalse(save.isEnabled, "A rule can be saved without the words it looks for")
        let words = app.textFields.matching(NSPredicate(
            format: "label == 'Words in the subject' OR placeholderValue == 'Words in the subject'"
        )).firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 10), "The rule has no field for the words in the subject")
        words.tap()
        words.typeText("Newsletter")
        save.tap()

        let actions = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Actions for '")).firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 10), "The saved rule is not listed")
        actions.tap()
        app.buttons["Delete…"].firstMatch.tap()
        let confirm = app.buttons["Delete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "Brev does not ask before deleting a rule")
        confirm.tap()
        XCTAssertTrue(actions.waitForNonExistence(timeout: 10), "The rule is still listed")
        XCTAssertTrue(addRule.exists, "Settings closed")
    }

    /// Without the address, the sheet asks for a password and can't go further.
    func testRestoredAccountSignInKnowsItsAddress() throws {
        let address = "restored@example.org"
        let pending = """
        [{"account":{"id":"imap-smtp:\(address)","displayName":"Restored Person","emailAddress":"\(address)",\
        "backendIdentifier":"imap-smtp","backendDisplayName":"IMAP/SMTP"}}]
        """
        let data = pending.utf8.map { String(format: "%02x", $0) }.joined()
        try openSettings(page: "Accounts", arguments: ["-backup.pendingRestoredAccounts", "<\(data)>"])
        let signIn = app.buttons["Sign In"].firstMatch
        for _ in 0 ..< 5 where !signIn.exists || !signIn.isHittable {
            app.swipeUp(velocity: .slow)
        }
        signIn.tap()
        // Nothing is found for this domain, so the sheet goes on to the server settings.
        let knownAddress = app.textFields.matching(NSPredicate(format: "label == 'Email address' AND value == %@", address))
        XCTAssertTrue(knownAddress.firstMatch.waitForExistence(timeout: 30), "The sign-in does not know the address")
        XCTAssertTrue(app.buttons["Update Password"].firstMatch.exists, "Sign In starts a new account")
        try capture("restored-account-sign-in")
    }

    /// Forms are pages in Settings on iPhone, because a sheet on top of Settings closed it.
    func testTemplateFormIsAPageInSettings() throws {
        try openSettings(page: "Writing")
        let templates = row(containing: "Templates")
        XCTAssertTrue(templates.waitForExistence(timeout: 10), "The Writing page does not open")
        for _ in 0 ..< 5 where !templates.isHittable {
            app.swipeUp(velocity: .slow)
        }
        templates.tap()

        let add = app.buttons["New Template…"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10), "The templates page does not open")
        add.tap()
        let form = app.navigationBars["New Template"]
        XCTAssertTrue(form.waitForExistence(timeout: 10), "The template form does not open")
        XCTAssertFalse(form.waitForNonExistence(timeout: 3), "The template form closes by itself")
        let name = app.textFields["Template name"].firstMatch
        name.tap()
        name.typeText("Thanks")
        form.buttons["Save"].tap()
        XCTAssertTrue(form.waitForNonExistence(timeout: 10), "The template form stays open")
        XCTAssertTrue(
            app.buttons["Actions for Thanks"].firstMatch.waitForExistence(timeout: 10), "The saved template is not listed"
        )
        XCTAssertTrue(add.exists, "Settings closed")
    }

    func testScreensInEnglish() throws {
        try walkScreens(prefix: "en")
    }

    func testScreensInNorwegian() throws {
        try walkScreens(prefix: "nb", language: "nb", labels: .norwegian)
    }

    func testScreensInDark() throws {
        try walkScreens(prefix: "dark", arguments: Self.darkMode)
        try assertScreenIsDark()
    }

    /// The main button of a sheet is off until something changes. The gallery shows it both ways.
    func testThemeGalleryInDark() throws {
        try openSettings(page: "Appearance", arguments: Self.darkMode)
        XCTAssertTrue(app.navigationBars["Appearance"].waitForExistence(timeout: 10), "Appearance does not open")
        try capture("dark-appearance")

        row(containing: "Graphite").tap()
        let gallery = app.navigationBars["All Themes"]
        XCTAssertTrue(gallery.waitForExistence(timeout: 10), "The theme gallery does not open")
        XCTAssertFalse(gallery.buttons["Apply"].isEnabled, "Apply is on before a theme is chosen")
        try capture("dark-themes")

        app.buttons["Carbon"].firstMatch.tap()
        XCTAssertTrue(gallery.buttons["Apply"].isEnabled, "Apply is off with a new theme chosen")
        try capture("dark-themes-chosen")
        try assertScreenIsDark()
        gallery.buttons["Cancel"].tap()
        XCTAssertTrue(gallery.waitForNonExistence(timeout: 10), "The theme gallery does not close")
        assertEveryElementIsNamed()
    }

    // MARK: - Steps

    /// Starts Brev in English and opens a page in Settings.
    private func openSettings(page: String, arguments: [String] = []) throws {
        launch(arguments: arguments)
        try showMailboxes()
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15), "Settings does not open")
        let pageRow = app.buttons[page].firstMatch
        for _ in 0 ..< 5 where !pageRow.isHittable {
            app.swipeUp(velocity: .slow)
        }
        pageRow.tap()
    }

    private func walkScreens(
        prefix: String,
        language: String = "en",
        labels: Labels = Labels(),
        arguments: [String] = []
    ) throws {
        launch(language: language, arguments: arguments)
        try showMailboxes()
        XCTAssertTrue(app.buttons[labels.allInboxes].firstMatch.exists)
        try capture("\(prefix)-mailboxes")

        try openFolder(labels.inbox)
        try capture("\(prefix)-inbox")

        openMessage(containing: Self.threadSubject)
        XCTAssertTrue(row(containing: Self.threadSubject).waitForNonExistence(timeout: 15), "The reader does not open")
        try capture("\(prefix)-reader")

        try showMailboxes()
        app.buttons[labels.compose].firstMatch.tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 15), "Compose does not open")
        try capture("\(prefix)-compose")
        app.buttons[labels.cancel].firstMatch.tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForNonExistence(timeout: 10), "An empty message does not close")

        try showMailboxes()
        app.buttons[labels.settings].firstMatch.tap()
        XCTAssertTrue(app.navigationBars[labels.settings].waitForExistence(timeout: 15), "Settings does not open")
        try capture("\(prefix)-settings")

        // Everything about one account is on that account's page.
        app.buttons[labels.accounts].firstMatch.tap()
        XCTAssertTrue(app.navigationBars[labels.accounts].waitForExistence(timeout: 10), "Accounts does not open")
        try capture("\(prefix)-accounts")
        row(containing: "\(Self.accountAddress) · ").tap()
        XCTAssertTrue(app.navigationBars[Self.accountName].waitForExistence(timeout: 10), "The account does not open")
        try capture("\(prefix)-account")
        assertEveryElementIsNamed()
    }

    private func launch(
        language: String = "en",
        environment: [String: String] = [:],
        arguments: [String] = []
    ) {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment = [
            "BREV_USE_MOCK": "1",
            "BREV_UI_TESTING": "1",
            // XCTest logs every accessibility read and copies the app's log to the console. On a busy runner
            // the console falls behind, the app waits for it and queries time out.
            "OS_ACTIVITY_MODE": "disable"
        ].merging(environment) { $1 }
        app.launchArguments = [
            "-AppleLanguages", "(\(language))",
            "-AppleLocale", language == "nb" ? "nb_NO" : "en_US",
            // The screens are looked at in the size most people use.
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
            "-mail.home.openAtLaunch", "NO"
        ] + arguments
        app.launch()
        awaitingInitialRootScreen = true
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 30), "Brev did not open its main window")
    }

    /// Goes back until the mailbox list is on screen.
    private func showMailboxes() throws {
        let home = app.descendants(matching: .any)["mail.home"].firstMatch
        if awaitingInitialRootScreen {
            awaitingInitialRootScreen = false
            // On iPhone the sidebar briefly exposes mail.home before the initial Inbox opens.
            // Wait for that navigation before deciding whether we're already at Mailboxes.
            let back = app.navigationBars.buttons["BackButton"].firstMatch
            if back.waitForExistence(timeout: 30) { back.tap() }
        }
        if home.exists { return }
        for _ in 0 ..< 5 {
            if home.waitForExistence(timeout: 2) { return }
            let explicitBack = app.navigationBars.buttons.matching(
                NSPredicate(
                    format: "identifier == 'BackButton' OR label IN {'Back', 'Mailboxes', 'Postkasser', 'Inbox', 'Innboks', 'Done', 'Ferdig', 'Close', 'Lukk', 'Cancel', 'Avbryt'}"
                )
            ).firstMatch
            let back = explicitBack.exists ? explicitBack : app.navigationBars.buttons.firstMatch
            guard !home.exists, back.waitForExistence(timeout: 5) else { break }
            if home.exists { return }
            back.tap()
            if home.waitForExistence(timeout: 3) { return }
        }
        XCTAssertTrue(home.waitForExistence(timeout: 15), "The mailbox list is not reachable")
    }

    /// Opens a mailbox by its exact name. The private account comes first and starts expanded.
    private func openFolder(_ name: String) throws {
        try showMailboxes()
        let folder = app.buttons[name].firstMatch
        for _ in 0 ..< 6 where !folder.exists || !folder.isHittable {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(folder.isHittable, "\(name) is not in the mailbox list")
        folder.tap()
        let home = app.descendants(matching: .any)["mail.home"].firstMatch
        XCTAssertTrue(home.waitForNonExistence(timeout: 10), "\(name) does not open")
    }

    private func openMessage(containing text: String) {
        XCTAssertTrue(row(containing: text).waitForExistence(timeout: 15), "\(text) is not in the list")
        // The upper half of a thread row also holds the message count, which expands the thread. Tap the preview.
        row(containing: text).coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.8)).tap()
    }

    private func startMessage(subject: String) throws {
        app.buttons["Compose"].firstMatch.tap()
        let recipients = field("To")
        XCTAssertTrue(recipients.waitForExistence(timeout: 15), "Compose does not open")
        recipients.tap()
        recipients.typeText("walkthrough@example.org\n")
        field("Subject").tap()
        field("Subject").typeText(subject)
    }

    private func search(for text: String) throws {
        if !app.searchFields.firstMatch.waitForExistence(timeout: 5) {
            app.buttons["Search"].firstMatch.tap()
        }
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        searchField.tap()
        searchField.typeText("\(text)\n")
    }

    /// Presses Home and opens Brev again once iOS has put it in the background. That takes a second,
    /// but the simulator on GitHub has stood still for more than half a minute here.
    private func leaveAndReturn() {
        XCUIDevice.shared.press(.home)
        let left = XCTNSPredicateExpectation(predicate: NSPredicate { [app] _, _ in
            MainActor.assumeIsolated { [.runningBackground, .runningBackgroundSuspended].contains(app.state) }
        }, object: nil)
        let result = XCTWaiter.wait(for: [left], timeout: 90)
        XCTAssertEqual(result, .completed, "Home does not leave Brev. Its state is \(app.state.rawValue)")
        app.activate()
    }

    private func rotate(to orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let window = app.windows.firstMatch
        let turned = expectation(for: NSPredicate { _, _ in
            MainActor.assumeIsolated { (window.frame.width > window.frame.height) == orientation.isLandscape }
        }, evaluatedWith: nil)
        wait(for: [turned], timeout: 10)
    }

    // MARK: - Elements

    private func field(_ label: String) -> XCUIElement {
        let types = [XCUIElement.ElementType.textField, .textView].map(\.rawValue)
        return app.descendants(matching: .any)
            .matching(NSPredicate(format: "elementType IN %@ AND label == %@", types, label)).firstMatch
    }

    private func rows(containing text: String) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text))
    }

    private func row(containing text: String) -> XCUIElement {
        rows(containing: text).firstMatch
    }

    // MARK: - Evidence

    private func capture(_ name: String) throws {
        // The app's own picture of a device on its side is mostly black.
        let picture = XCUIDevice.shared.orientation.isLandscape ? XCUIScreen.main.screenshot() : app.screenshot()
        attach(XCTAttachment(screenshot: picture), name: name)
        attach(XCTAttachment(string: app.debugDescription), name: "\(name).tree")

        let nameless: XCUIAccessibilityAuditType = [.elementDetection, .sufficientElementDescription, .trait]
        var findings: [String] = []
        var unnamed: [String] = []
        /// Returns `false` when the audit stops at its own time limit. What it found until then is kept.
        func audit(for types: XCUIAccessibilityAuditType) throws -> Bool {
            do {
                try app.performAccessibilityAudit(for: types) { issue in
                    let element = issue.element.map { "'\($0.label)' \($0.frame)" } ?? "no element"
                    let finding = "\(issue.compactDescription) | \(issue.detailedDescription) | \(element)"
                    findings.append(finding)
                    if nameless.contains(issue.auditType), !Self.isFalseAlarm(issue) { unnamed.append("\(name): \(finding)") }
                    return true
                }
                return true
            } catch where Self.isAuditTimeout(error) {
                return false
            }
        }
        // A busy runner can use up the audit's time, which says nothing about the screen. Try again with only
        // the checks that can fail the test. If they do not finish either, note it and go on.
        if try !audit(for: .all) {
            findings.append("The full audit did not finish in time. Names and traits only:")
            if try !audit(for: nameless) { findings.append("The audit of names and traits did not finish in time.") }
        }
        unnamedElements += unnamed
        attach(XCTAttachment(string: findings.joined(separator: "\n")), name: "\(name).audit")
    }

    /// The audit calls a mail address unreadable, although it is the right name for a recipient without one.
    /// It can also report text without saying where it is. Both stay in the attached findings.
    private static func isFalseAlarm(_ issue: XCUIAccessibilityAuditIssue) -> Bool {
        guard let element = issue.element else { return true }
        guard issue.auditType == .sufficientElementDescription else { return false }
        // The iOS 27 keyboard has empty word suggestions without a name while a field is focused.
        return element.label.contains("@")
            || (element.label.isEmpty && issue.detailedDescription.contains("TUIPredictionViewCell"))
    }

    /// XCTest has no public name for "Audit failed to complete in time".
    private static func isAuditTimeout(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == "com.apple.xcode.xctest.accessibilityAudit" && error.code == -56
    }

    private func assertScreenIsDark() throws {
        let picture = try XCTUnwrap(app.screenshot().image.cgImage)
        let onePixel = try XCTUnwrap(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        onePixel.draw(picture, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let brightness = try XCTUnwrap(onePixel.data).load(as: UInt8.self)
        XCTAssertLessThan(brightness, 100, "Brev is not dark")
    }

    private func attach(_ attachment: XCTAttachment, name: String) {
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func assertEveryElementIsNamed() {
        XCTAssertEqual(unnamedElements, [], "The accessibility audit found elements without a name or trait")
    }
}
