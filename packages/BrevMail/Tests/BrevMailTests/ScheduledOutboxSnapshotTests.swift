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
import SnapshotTesting
import SwiftUI
import Testing

@Suite("Scheduled outbox snapshots")
@MainActor
struct ScheduledOutboxSnapshotTests {
    @Test("the Outbox lists mail to send, then changes to sync", arguments: [false, true])
    func outbox(dark: Bool) {
        let theme = (dark ? BrevTheme.brevMonoDark : .brevMonoLight).withActionAccent
        let view = OutboxFixture.list()
            .frame(width: 520, height: 520)
            .background(theme.bgPrimary.color).brevTheme(theme).tint(theme.accent.color)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        assertSnapshot(of: host, as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 520, height: 520)),
                       named: dark ? "outbox-dark" : "outbox-light",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }
}
#endif
