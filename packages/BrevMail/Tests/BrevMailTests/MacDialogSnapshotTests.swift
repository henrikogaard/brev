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

#if os(macOS)
import AppKit
import BrevBackend
import BrevCalendar
import BrevDesign
@testable import BrevMail
import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

/// The Mac dialogs share one frame, so their pictures are kept together.
@Suite("Mac dialog snapshots", .serialized)
@MainActor
struct MacDialogSnapshotTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    /// The same clock time everywhere, so the pictures do not depend on the
    /// time zone of the Mac that draws them.
    private static let now = calendar.date(
        from: DateComponents(year: 2026, month: 5, day: 28, hour: 9, minute: 30)
    ) ?? .distantPast

    private static let header = MessageHeader(
        id: "m1",
        threadID: "t1",
        folderID: "inbox",
        from: Correspondent(name: "Alex Rivera", email: "alex@example.org"),
        subject: "Quarterly report follow-up",
        snippet: "Preview",
        date: now,
        isRead: false,
        isFlagged: false
    )
    private static let folders = [
        Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 4),
        Folder(id: "archive", name: "Archive", role: .archive),
        Folder(id: "receipts", name: "Receipts", role: .custom, unreadCount: 2),
        Folder(id: "travel", name: "Travel", role: .custom),
        Folder(id: "trash", name: "Trash", role: .trash)
    ]

    private static func sections() -> [MailSourceSection] {
        let account = BrevAccount.preview
        return MockBackend.previewMailboxes(for: account).map {
            MailSourceSection(
                id: MailSourceID(accountID: account.id, mailboxID: $0.id),
                account: account,
                mailbox: $0,
                folders: folders
            )
        }
    }

    @Test("tasks and notes from a message")
    func taskAndNote() throws {
        let task = try #require(MessageTaskDraftBuilder.draft(for: Self.header, accountID: "acct"))
        snapshot("create-task") {
            MessageTaskSheet(draft: task, create: { _ in throw CancellationError() }, onClose: {})
        }
        snapshot("task-unavailable") {
            MessageTaskUnavailableSheet(onClose: {})
        }
        snapshot("note") {
            MessageNoteSheet(header: Self.header, note: nil, onSave: { _ in }, onDelete: {}, onClose: {})
        }
    }

    @Test("a meeting from a message")
    func meeting() throws {
        let draft = try #require(
            MessageEventDraftBuilder.draft(for: Self.header, accountID: "acct", referenceDate: Self.now)
        )
        snapshot("create-meeting") {
            MessageEventSheet(draft: draft, create: { _ in throw CancellationError() }, onClose: {})
        }
    }

    @Test("saying what a message should say")
    func description() {
        snapshot("description") {
            ComposeDescriptionSheet(
                description: .constant("Thank Alex for the report and ask for the numbers behind page 4."),
                serviceLabel: "Sent to: Snapshot AI",
                onWrite: {},
                onClose: {}
            )
        }
    }

    @Test("choosing a folder")
    func moveTo() {
        snapshot("move-to", size: CGSize(width: 400, height: 460)) {
            MoveToSheet(
                allFolders: Self.folders,
                messageIDs: ["m1"],
                currentFolderID: "inbox",
                onMove: { _, _ in },
                onCreateFolder: { Folder(id: $0, name: $0, role: .custom) }
            )
        }
    }

    @Test("message properties")
    func properties() {
        snapshot("properties", size: CGSize(width: 600, height: 540)) {
            MessageDetailsSheet(header: Self.header, tab: .properties, loadSource: { "" }, onClose: {})
        }
    }

    @Test("choosing a time")
    func times() {
        snapshot("snooze", fittingWidth: 400) {
            SnoozePickerView(
                header: Self.header,
                sourceID: nil,
                now: { Self.now },
                calendar: Self.calendar,
                onConfirm: { _ in },
                onCancel: {}
            )
        }
        snapshot("follow-up", fittingWidth: 400) {
            FollowUpDatePickerView(
                header: Self.header,
                existingReminder: FollowUpReminder(
                    messageID: Self.header.id,
                    threadID: Self.header.threadID,
                    dueAt: Self.now.addingTimeInterval(60 * 60 * 24)
                ),
                now: { Self.now },
                calendar: Self.calendar,
                onConfirm: { _ in },
                onRemove: {},
                onCancel: {}
            )
        }
        snapshot("schedule-send", fittingWidth: 400) {
            ScheduleSendSheet(
                scheduledDate: nil,
                unscheduled: .removesSchedule,
                now: { Self.now },
                calendar: Self.calendar,
                locale: Locale(identifier: "en_US"),
                onConfirm: { _ in }
            )
        }
        snapshot("schedule-send-own-date", fittingWidth: 400) {
            ScheduleSendSheet(
                scheduledDate: Self.now.addingTimeInterval(60 * 60 * 30),
                unscheduled: .sendsNow,
                showsCustomDate: true,
                now: { Self.now },
                calendar: Self.calendar,
                locale: Locale(identifier: "en_US"),
                onConfirm: { _ in }
            )
        }
    }

    @Test("inserting a link")
    func link() {
        snapshot("link") {
            ComposeLinkSheet(
                input: ComposeLinkSheetInput(
                    urlString: "https://example.com/plan",
                    displayText: "Quarterly plan",
                    hasExistingLink: true
                ),
                onConfirm: { _, _ in },
                onRemove: {}
            )
        }
    }

    @Test("message templates")
    func templates() {
        let settings = MessageTemplateSettings(templates: [
            MessageTemplate(
                id: "t1",
                name: "Weekly update",
                body: "Hi team,\nHere is what we finished this week and what comes next.",
                subject: "Status this week",
                createdAt: Self.now
            ),
            MessageTemplate(
                id: "t2",
                name: "Out of office",
                body: "I'm away until Monday and will reply when I'm back.",
                createdAt: Self.now
            )
        ])
        for (name, value) in [("templates", settings), ("templates-empty", .defaults)] {
            snapshot(name, size: CGSize(width: 440, height: 420)) {
                TemplatePickerView(
                    templateSettings: value,
                    accountID: nil,
                    canSaveMessage: true,
                    onInsert: { _ in },
                    onSaveAsTemplate: { _ in }
                )
            }
        }
    }

    @Test("the steps before a Google Drive file is attached")
    func drive() {
        let size = CGSize(width: 560, height: 420)
        let title = "Attach from Google Drive"
        let file = GoogleDrivePick(
            id: "1", name: "Plans for the spring", mimeType: "application/vnd.google-apps.document",
            url: "https://docs.google.com/1"
        )
        snapshot("drive-permission", size: size) {
            GoogleDriveSheetChrome(title: title) {
                GoogleDriveStep(problem: nil) { GoogleDriveOptInPrompt(onEnable: {}) }
            }
        }
        // Shown on iPhone and iPad, where a tap on Google's page opens a folder.
        snapshot("drive-folder-hint", size: size) {
            GoogleDriveSheetChrome(title: "Save to Google Drive") {
                GoogleDriveStep(problem: nil) { GoogleDriveFolderHint(onContinue: {}) }
            }
        }
        snapshot("drive-file", size: size) {
            GoogleDriveSheetChrome(title: title) {
                GoogleDriveStep(problem: "Google Drive didn't answer. Check your internet connection and try again.") {
                    GoogleDriveChosenFile(pick: file, onChoose: { _ in }, onPickAgain: {})
                }
            }
        }
    }

    @Test("cleaning up from Today says who the mail is from")
    func cleanUp() {
        let source = MailSourceID(accountID: "acct", mailboxID: "box")
        func item(_ sender: String, _ category: QuickSweepCategory) -> QuickSweepMessageRef {
            QuickSweepMessageRef(
                sourceID: source,
                header: MessageHeader(
                    id: sender, threadID: sender, folderID: "inbox",
                    from: Correspondent(name: sender, email: "news@example.org"),
                    subject: "Offer", snippet: "", date: Self.now
                ),
                category: category
            )
        }
        snapshot("clean-up") {
            TodayCleanUpSheet(
                summary: QuickSweepSummary(
                    expiredSignInItems: [item("GitHub", .expiredSignIn)],
                    resolvedAlertItems: [],
                    unreadPromotionItems: ["Northwind", "The Coastal Post", "Studio Nord"].map {
                        item($0, .unreadPromotions)
                    }
                ),
                onSweep: { _ in },
                onClose: {}
            )
        }
    }

    @Test("a sender's contact card")
    func contact() {
        let contact = PIMContact(
            id: "c", sourceID: "s1", collectionID: "c1", providerItemKey: "c", displayName: "Alex Rivera",
            givenName: "Alex", familyName: "Rivera", organization: "Northwind", jobTitle: "Finance",
            emails: [.init(label: "work", value: "alex@example.org")], syncedAt: Self.now
        )
        snapshot("contact") {
            SenderContactDetailSheet(
                contact: contact, actions: MailSenderContactActions(), onClose: {}, onChanged: {}, onOpenInContacts: {}
            )
        }
    }

    @Test("every keyboard shortcut in one window")
    func shortcuts() {
        snapshot("shortcuts", size: CGSize(width: 440, height: 520)) { KeyboardShortcutsHelpView() }
    }

    @Test("choosing favorites and their order")
    func favorites() {
        let candidates = MailboxFavorite.candidates(sections: [("work", "Work"), ("private", "Private")].map { id, name in
            let account = BrevAccount(id: id, displayName: name, emailAddress: "\(id)@example.org")
            return MailSourceSection(
                id: MailSourceID(accountID: id, mailboxID: id),
                account: account,
                mailbox: Mailbox(id: id, email: account.emailAddress, displayName: name),
                folders: [
                    Folder(id: "inbox", name: "Inbox", role: .inbox),
                    Folder(id: "drafts", name: "Drafts", role: .drafts),
                    Folder(id: "sent", name: "Sent", role: .sent)
                ]
            )
        })
        var favorites = MailboxFavorites()
        favorites.setVisible(true, id: candidates[3].id)
        snapshot("favorites") { MailboxFavoritesEditor(data: .constant(favorites.data), candidates: candidates) }
    }

    @Test("choosing mailboxes the first time")
    func mailboxes() {
        snapshot("choose-mailboxes") {
            InitialMailboxSelectionSheet(
                sourceSections: Self.sections(),
                initialPreferences: .init(),
                onSave: { _ in },
                onSkip: {}
            )
        }
    }
}

/// Draws a Mac dialog in one light and one dark theme: at the size of its
/// window, or as tall as its content for a dialog shown as a sheet.
@MainActor
private func snapshot(
    _ name: String,
    size windowSize: CGSize? = nil,
    fittingWidth: CGFloat? = nil,
    testName: String = #function,
    @ViewBuilder _ content: () -> some View
) {
    let isRecording = ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES"
    for theme in [BrevTheme.brevMonoLight, .brevMonoDark] {
        let isDark = theme.mode == .dark
        let view = content()
            .frame(width: windowSize?.width ?? fittingWidth, height: windowSize?.height)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
            .tint(theme.accent.color)
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.controlActiveState, .key)
            .environment(\.locale, Locale(identifier: "en_US"))
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        let size = windowSize ?? host.view.fittingSize
        host.view.frame = CGRect(origin: .zero, size: size)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: size),
            named: name + (isDark ? "-dark" : "-light"),
            record: isRecording ? .all : nil,
            testName: testName
        )
    }
}
#endif
