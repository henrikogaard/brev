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
@testable import BrevMail
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing
import UIKit

/// Layout coverage for the iOS PIM covers — `CalendarRootView`,
/// `ContactsRootView`, `TasksRootView` are presented as full-screen
/// covers from the mailbox surface. The views carry a macOS window
/// minimum (`minWidth: 760`); on iPhone that minimum must not apply or
/// the cover lays out wider than the screen and pushes its own Done
/// affordance offscreen-left (2026-09-27 UI/UX review N-H1).
@Suite("PIM root view snapshots")
@MainActor
struct PIMRootViewSnapshotTests {
    private func snapshot(
        _ view: some View,
        named name: String,
        on device: ViewImageConfig = .iPhone13Pro
    ) {
        let theme = BrevTheme.brevPaper
        let host = UIHostingController(rootView: view.brevTheme(theme))
        host.overrideUserInterfaceStyle = .light
        host.view.backgroundColor = .clear
        assertSnapshot(
            of: host,
            as: .image(on: device, traits: .init(displayScale: 2)),
            named: name,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES"
                ? .all : nil,
            testName: "snapshot(_:named:)"
        )
    }

    @Test("unfolded covers place setup and Done together without a sidebar")
    func unfoldedCovers() {
        let duo = ViewImageConfig(
            size: CGSize(width: 669, height: 951),
            traits: UITraitCollection(horizontalSizeClass: .regular)
        )
        snapshot(CalendarRootView(model: CalendarBrowsingModel(), onDismiss: {}, onOpenSettings: { _ in }),
                 named: "calendar-cover-duo", on: duo)
        snapshot(ContactsRootView(model: ContactsBrowsingModel(), onDismiss: {}, onOpenSettings: { _ in }),
                 named: "contacts-cover-duo", on: duo)
        snapshot(TasksRootView(model: TasksBrowsingModel(), onDismiss: {}, onOpenSettings: { _ in }),
                 named: "tasks-cover-duo", on: duo)
    }

    @Test("the page while an organizer opens has the theme's background")
    func loadingBackground() throws {
        let frame = CGRect(x: 0, y: 0, width: 300, height: 300)
        let page = PIMLoadingState(title: "Loading calendars…")
            .frame(width: frame.width, height: frame.height)
            .background(Color.white)
            .brevTheme(.brevPaper)

        // Host the UIKit spinner directly. ImageRenderer cannot flatten it.
        let host = UIHostingController(rootView: page)
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        let window = UIWindow(frame: frame)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        host.view.frame = frame
        host.view.layoutIfNeeded()

        // Draw the corner directly while the bitmap's storage is pinned.
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(
                data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            host.view.layer.render(in: context)
        }
        #expect(pixel[3] == 255)
        #expect(pixel != [255, 255, 255, 255], "the page is white in a theme that isn't")
    }

    @Test("Calendar cover lays out within iPhone bounds")
    func calendarCoverCompact() {
        snapshot(
            CalendarRootView(model: CalendarBrowsingModel(), onDismiss: {}, onOpenSettings: { _ in }),
            named: "calendar-cover-compact"
        )
    }

    @Test("Contacts cover lays out within iPhone bounds")
    func contactsCoverCompact() {
        snapshot(
            ContactsRootView(model: ContactsBrowsingModel(), onDismiss: {}, onOpenSettings: { _ in }),
            named: "contacts-cover-compact"
        )
    }

    @Test("Tasks cover lays out within iPhone bounds")
    func tasksCoverCompact() {
        snapshot(
            TasksRootView(model: TasksBrowsingModel(), onDismiss: {}, onOpenSettings: { _ in }),
            named: "tasks-cover-compact"
        )
    }
}
#endif
