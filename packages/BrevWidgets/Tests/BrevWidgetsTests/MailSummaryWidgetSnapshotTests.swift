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

#if os(macOS) && canImport(WidgetKit)
import AppKit
@testable import BrevWidgets
import SnapshotTesting
import SwiftUI
import Testing
import WidgetKit

@Suite("Mail summary widget snapshots", .serialized)
@MainActor
struct MailSummaryWidgetSnapshotTests {
    /// The moment the widget shows: 9 October 2026 at 10:20 in Greenwich.
    private let now = Date(timeIntervalSince1970: 1_791_541_200)

    /// The colours Brev writes for the Paper and Graphite themes.
    private let palette = WidgetPalette(
        background: WidgetColor(light: "#FAF9F6", dark: "#1C1C1D"),
        text: WidgetColor(light: "#232220", dark: "#F3F2F0"),
        secondaryText: WidgetColor(light: "#5D5A53", dark: "#BBBBC0"),
        accent: WidgetColor(light: "#75552F", dark: "#C9C9CD")
    )
    private let home = WidgetColor(light: "#1F6FEB", dark: "#6CA8FF")
    private let work = WidgetColor(light: "#C4362E", dark: "#FF8A80")

    private var previews: [WidgetMessagePreview] {
        [
            preview("Ina Nordmann", "Re: Release checklist", minutesAgo: 8, account: "Privat", color: home, isUnread: true),
            preview("Ola Hansen", "Lunch tomorrow?", minutesAgo: 95, account: "Work", color: work, isUnread: true),
            preview(
                "GitHub",
                "[brev] New comment on pull request",
                minutesAgo: 1500,
                account: "Work",
                color: work,
                isUnread: false
            )
        ]
    }

    private func preview(
        _ sender: String,
        _ subject: String,
        minutesAgo: Double,
        account: String,
        color: WidgetColor,
        isUnread: Bool
    ) -> WidgetMessagePreview {
        WidgetMessagePreview(
            senderName: sender,
            subject: subject,
            receivedAt: now.addingTimeInterval(-60 * minutesAgo),
            accountName: account,
            accountColor: color,
            isUnread: isUnread
        )
    }

    private func snapshot(
        unread: Int, previews: [WidgetMessagePreview], showsPreviews: Bool = true
    ) -> WidgetSnapshot {
        WidgetSnapshot(
            generatedAt: now, totalUnread: unread, previews: previews, showsPreviews: showsPreviews, palette: palette
        )
    }

    @Test("the newest messages have the theme's colours, clock times and unread marks", arguments: [
        (WidgetFamily.systemSmall, false),
        (WidgetFamily.systemSmall, true),
        (WidgetFamily.systemMedium, false),
        (WidgetFamily.systemMedium, true)
    ] as [(WidgetFamily, Bool)])
    func populated(family: WidgetFamily, dark: Bool) {
        assertWidget(
            snapshot(unread: 7, previews: previews),
            family: family,
            dark: dark,
            named: "populated-\(family == .systemMedium ? "medium" : "small")-\(dark ? "dark" : "light")"
        )
    }

    /// Before Brev has written anything the widget has only the system's colours.
    @Test("a widget nobody has opened Brev for says so", arguments: [false, true])
    func empty(dark: Bool) {
        assertWidget(nil, family: .systemMedium, dark: dark, named: "empty-medium-\(dark ? "dark" : "light")")
    }

    @Test("a widget without messages says why", arguments: [false, true])
    func withoutMessages(previewsOff: Bool) {
        assertWidget(
            snapshot(unread: previewsOff ? 7 : 0, previews: [], showsPreviews: !previewsOff),
            family: .systemSmall,
            dark: false,
            named: previewsOff ? "previews-off" : "caught-up"
        )
    }

    private func assertWidget(
        _ snapshot: WidgetSnapshot?,
        family: WidgetFamily,
        dark: Bool,
        named name: String,
        testName: String = #function
    ) {
        // The exact points matter less than the shape: 1:1 for small, about 2:1 for medium.
        let size = family == .systemMedium ? CGSize(width: 329, height: 155) : CGSize(width: 158, height: 158)
        let background = WidgetColors(snapshot?.palette, isDark: dark).background
        let view = MailSummaryWidgetView(entry: MailSummaryEntry(date: now, snapshot: snapshot), familyOverride: family)
            // The system adds the margin and the background around a real widget.
            .padding(16)
            .frame(width: size.width, height: size.height)
            .background { Rectangle().fill(background) }
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.timeZone, .gmt)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.view.frame = CGRect(origin: .zero, size: size)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: size),
            named: name,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil,
            testName: testName
        )
    }
}

#endif
