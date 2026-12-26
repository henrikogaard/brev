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
@testable import BrevMail
import BrevThemes
import Foundation
import SnapshotTesting
import SwiftUI
import Testing

/// Snapshot coverage for the menu-bar status content (ADR-0075).
/// Set `RECORD_SNAPSHOTS=YES` to record or refresh the baseline.
@Suite("Background mail status snapshots")
@MainActor
struct BackgroundMailStatusViewSnapshotTests {
    // The view formats this in the machine's zone, so the fixture is a local wall-clock time.
    private static let lastCheck = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 8))!

    @Test("in-flight check reports Checking", arguments: ["light", "dark"])
    func checking(mode: String) {
        assertStatus(
            presentation: BackgroundMailStatusPresentation(
                unreadCount: 3,
                isRefreshing: true
            ),
            named: "checking-\(mode)",
            mode: mode
        )
    }

    @Test("successful check reports the time", arguments: ["light", "dark"])
    func lastChecked(mode: String) {
        assertStatus(
            presentation: BackgroundMailStatusPresentation(
                unreadCount: 0,
                lastSuccessfulRefresh: Self.lastCheck
            ),
            named: "last-checked-\(mode)",
            mode: mode
        )
    }

    @Test("failed check surfaces the provider-neutral summary", arguments: ["light", "dark"])
    func failed(mode: String) {
        assertStatus(
            presentation: BackgroundMailStatusPresentation(
                unreadCount: 1,
                lastFailureSummary: "Connection timed out"
            ),
            named: "failed-\(mode)",
            mode: mode
        )
    }

    @Test("manual schedule discloses push-only listening", arguments: ["light", "dark"])
    func manual(mode: String) {
        assertStatus(
            presentation: BackgroundMailStatusPresentation(
                unreadCount: 0,
                isManualSchedule: true
            ),
            named: "manual-\(mode)",
            mode: mode
        )
    }

    @Test("Visible accounts, an imminent call and a later appointment", arguments: ["light", "dark"])
    func shortcuts(mode: String) {
        let sections = ["studio", "home"].enumerated().map { index, name in
            let address = "\(name)@example.org"
            return MailSourceSection(
                id: MailSourceID(accountID: name, mailboxID: "main"),
                account: BrevAccount(id: name, displayName: "Alex", emailAddress: address),
                mailbox: Mailbox(id: "main", email: address, displayName: "Alex"),
                folders: [Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: index + 1)]
            )
        }
        let coordinator = BackgroundMailCoordinator()
        coordinator.menu.update(sections: sections, settings: .defaults, allowsCalendar: false)
        var status = BackgroundMailStatusPresentation(coordinator: coordinator)
        status.lastSuccessfulRefresh = Self.lastCheck
        let standup = snapshotMeeting(title: "Standup", start: Self.lastCheck.addingTimeInterval(300),
                                      end: Self.lastCheck.addingTimeInterval(1200))
        status.meetings = [
            BackgroundMailMeeting(id: standup.id, title: standup.title, start: standup.start,
                                  end: standup.end, join: standup.meeting),
            BackgroundMailMeeting(id: "lunch", title: "Team lunch", start: Self.lastCheck.addingTimeInterval(14400),
                                  end: Self.lastCheck.addingTimeInterval(18000), join: nil)
        ]
        assertStatus(presentation: status, named: "shortcuts-\(mode)", mode: mode)
    }

    private func assertStatus(
        presentation: BackgroundMailStatusPresentation,
        named name: String,
        mode: String
    ) {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        // The original status references use a 24-hour clock. Keep host preferences
        // from turning 08:00 into 8:00 AM on a different build machine.
        var presentation = presentation
        presentation.timeLocale = Locale(identifier: "en_GB")
        if !presentation.inboxes.isEmpty {
            let size = CGSize(width: 400, height: 390)
            let content = VStack(alignment: .leading, spacing: 8) {
                BackgroundMailStatusView(
                    presentation: presentation, onOpenInbox: { _ in }, onNewMessage: { _ in },
                    onCheckNow: {}, onOpenBrev: {}, onQuitBrev: {}
                )
            }
            .padding(16)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.colorScheme, theme.mode.colorScheme)
            let host = NSHostingController(rootView: content)
            host.view.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
            host.view.frame = CGRect(origin: .zero, size: size)
            host.view.needsLayout = true
            host.view.layoutSubtreeIfNeeded()
            assertSnapshot(
                of: organizerImage(of: host, size: size),
                as: .image(precision: 0.99, perceptualPrecision: 0.98),
                named: name,
                record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
            )
            return
        }
        let view = BackgroundMailStatusView(
            presentation: presentation,
            onCheckNow: {},
            onOpenBrev: {},
            onQuitBrev: {}
        )
        .frame(width: 320)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)

        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 160)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 320, height: 160)),
            named: name,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }
}
#endif
