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

#if canImport(UIKit)
import BrevBackend
import BrevDesign
@testable import BrevMail
import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing
import UIKit

/// Phone-width snapshots of the compose sheets that became native iOS sheets
/// (Insert Link, Schedule Send, Templates, the Drive sheet chrome) and of the
/// compose header with Cc/Bcc revealed.
@Suite("Compose native sheet snapshots", .serialized)
@MainActor
struct ComposeNativeSheetsSnapshotTests {
    private static let phone = CGSize(width: 390, height: 844)
    private static let traits = UITraitCollection(displayScale: 2)

    private func snapshot(
        _ view: some View,
        named name: String,
        size: CGSize = phone,
        traits: UITraitCollection = ComposeNativeSheetsSnapshotTests.traits,
        theme: BrevTheme = .brevPaper,
        fileID: StaticString = #fileID,
        file: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line
    ) {
        // The app gives every sheet its colours this way.
        let host = UIHostingController(rootView: view
            .brevSheetAppearance(theme.withActionAccent)
            .background(theme.bgPrimary.color.ignoresSafeArea())
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.timeZone, TimeZone(identifier: "UTC")!)
            .htmlBodyRenderTarget(.staticSnapshot))
        // A real window gives navigation bars and the searchable drawer their
        // normal appearance; a detached hosting view renders them washed out.
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        host.overrideUserInterfaceStyle = theme.mode == .dark ? .dark : .light
        window.overrideUserInterfaceStyle = host.overrideUserInterfaceStyle
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.frame = CGRect(origin: .zero, size: size)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        assertSnapshot(
            of: host,
            as: .image(size: size, traits: .init(traitsFrom: [
                traits, .init(userInterfaceStyle: host.overrideUserInterfaceStyle)
            ])),
            named: name,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil,
            fileID: fileID,
            file: file,
            testName: testName,
            line: line
        )
    }

    @Test("Insert Link sheet is a native form with Cancel and Insert in the navigation bar")
    func linkSheet() {
        snapshot(
            ComposeLinkSheet(
                input: ComposeLinkSheetInput(urlString: "", displayText: "Quarterly plan", hasExistingLink: false),
                onConfirm: { _, _ in },
                onRemove: {}
            ),
            named: "new-link"
        )
    }

    @Test("Insert Link sheet offers Remove Link when the selection already has a link")
    func linkSheetExistingLink() {
        snapshot(
            ComposeLinkSheet(
                input: ComposeLinkSheetInput(
                    urlString: "https://example.com/plan",
                    displayText: "Quarterly plan",
                    hasExistingLink: true
                ),
                onConfirm: { _, _ in },
                onRemove: {}
            ),
            named: "existing-link"
        )
    }

    @Test("Write from Description asks with an example and names the service")
    func description() {
        snapshot(
            ComposeDescriptionSheet(
                description: .constant("Thank Alex for the report and ask for the numbers behind page 4."),
                serviceLabel: "Sent to: Snapshot AI",
                onWrite: {},
                onClose: {}
            ),
            named: "description"
        )
    }

    @Test("an AI suggestion under a message on iPhone", arguments: [false, true])
    func suggestion(largeText: Bool) {
        let preview = ComposeAIPreviewState(
            id: 1,
            action: .shortcut(.formal, scope: .wholeDraft),
            request: ComposeAIShortcutRequest(
                action: .formal, bodyText: "tuesday is fine, see you then", target: .wholeDraft
            ),
            providerLabel: "Sent to: Snapshot AI",
            phase: .success("Tuesday suits me well. I look forward to seeing you then.")
        )
        snapshot(
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                BrevDivider()
                ComposeAIPreviewPanel(preview: preview, isDocked: false, horizontalInset: BrevSpacing.xl) {
                    ComposeAIPreviewActions(
                        preview: preview, canReplace: true, canInsert: true, canRetry: true,
                        onReplace: {}, onInsert: {}, onCopy: {}, onRetry: {}, onCancel: {}
                    )
                }
                .background(BrevWindowSurfaceBackground(role: .utility))
            }
            .dynamicTypeSize(largeText ? .accessibility3 : .large),
            named: largeText ? "ax3" : "standard",
            size: CGSize(width: 390, height: 700)
        )
    }

    @Test("Schedule Send offers ready-made times and a page for a date of your own")
    func scheduleSendSheet() {
        let now = Date(timeIntervalSince1970: 1_779_960_600)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        calendar.locale = Locale(identifier: "en_US")
        let locale = Locale(identifier: "en_US")
        snapshot(
            ScheduleSendSheet(
                scheduledDate: nil,
                unscheduled: .removesSchedule,
                now: { now },
                calendar: calendar,
                locale: locale,
                onConfirm: { _ in }
            ),
            named: "quick-picks"
        )
        snapshot(
            ScheduleSendSheet(
                scheduledDate: now.addingTimeInterval(60 * 60 * 30),
                unscheduled: .removesSchedule,
                showsCustomDate: true,
                now: { now },
                calendar: calendar,
                locale: locale,
                onConfirm: { _ in }
            ),
            named: "custom-date"
        )
    }

    @Test("Template picker is a searchable list with Done in the navigation bar")
    func templatePicker() {
        let settings = MessageTemplateSettings(templates: [
            MessageTemplate(
                id: "t1",
                name: "Meeting follow-up",
                body: "Thanks for your time today. Notes and next steps below.",
                subject: "Follow-up",
                isPinned: true,
                createdAt: Date(timeIntervalSince1970: 1_779_000_000)
            ),
            MessageTemplate(
                id: "t2",
                name: "Out of office",
                body: "I'm away until Monday and will reply when I'm back.",
                createdAt: Date(timeIntervalSince1970: 1_779_000_100)
            )
        ])
        snapshot(
            TemplatePickerView(
                templateSettings: settings,
                accountID: nil,
                canSaveMessage: true,
                onInsert: { _ in },
                onSaveAsTemplate: { _ in }
            ),
            named: "templates"
        )
        snapshot(
            TemplatePickerView(
                templateSettings: .defaults,
                accountID: nil,
                canSaveMessage: false,
                onInsert: { _ in },
                onSaveAsTemplate: { _ in }
            ),
            named: "templates-empty"
        )
    }

    @Test("Drive sheet chrome fits the phone instead of imposing a 560 pt minimum width")
    func driveSheetChrome() {
        snapshot(
            GoogleDriveSheetChrome(title: "Google Drive") {
                Text(verbatim: "Drive content")
            },
            named: "chrome"
        )
    }

    @Test("Cc and Bcc rows render with their recipients")
    func ccBccExpanded() {
        let backend = MockBackend()
        snapshot(
            ComposeView(
                backend: backend,
                from: backend.account,
                prefill: ComposePrefill(
                    to: ["ingrid.halvorsen@acme.example"],
                    cc: ["marte@example.org"],
                    bcc: ["archive@example.org"],
                    subject: "Stavanger rollout"
                )
            )
            .environment(\.horizontalSizeClass, .compact),
            named: "cc-bcc",
            theme: .brevMonoLight
        )
    }
}
#endif
