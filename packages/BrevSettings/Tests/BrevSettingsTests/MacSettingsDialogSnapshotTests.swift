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
import BrevDesign
@testable import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

/// The dialogs Settings opens on the Mac.
@Suite("Mac settings dialog snapshots", .serialized)
@MainActor
struct MacSettingsDialogSnapshotTests {
    private static let rule = ServerRule(
        id: "1",
        name: "Receipts",
        isEnabled: true,
        conditions: [.senderContains("shop@example.org"), .hasAttachment],
        actions: [.moveToFolder(id: "receipts"), .markRead]
    )

    @Test("rules use the same form on this Mac and on the server")
    func rules() {
        snapshot("local-rule", size: CGSize(width: 560, height: 460)) {
            LocalRuleEditorSheet(draft: RuleEditorDraft(rule: Self.rule), onSave: { _ in }, onClose: {})
        }
        snapshot("new-server-rule", size: CGSize(width: 560, height: 500)) {
            ServerRuleEditorView(draft: .newServerRule(), backend: MockBackend(), onSave: { _ in }, onClose: {})
        }
    }

    @Test("connecting a calendar server follows the theme")
    func calendarServer() {
        snapshot("calendar-server", size: CGSize(width: 500, height: 640)) {
            PIMSourceConnectSheet(
                title: "Connect Calendar or Contacts Server",
                submitTitle: "Connect",
                showsEndpointFields: true,
                isSubmitting: false,
                connectError: nil,
                onSubmit: { _ in false }
            )
        }
        snapshot("calendar-server-failed", size: CGSize(width: 500, height: 420)) {
            PIMSourceConnectSheet(
                title: "Reconnect",
                submitTitle: "Reconnect",
                showsEndpointFields: false,
                isSubmitting: false,
                connectError: "The server rejected the password.",
                didAttemptSubmit: true,
                onSubmit: { _ in false }
            )
        }
    }
}

/// Draws a Mac dialog at a fixed size in one light and one dark theme.
@MainActor
private func snapshot(
    _ name: String,
    size: CGSize,
    testName: String = #function,
    @ViewBuilder _ content: () -> some View
) {
    let isRecording = ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES"
    for theme in [BrevTheme.brevMonoLight, .brevMonoDark] {
        let isDark = theme.mode == .dark
        let view = content()
            .frame(width: size.width, height: size.height)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
            .tint(theme.accent.color)
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.controlActiveState, .key)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.timeZone, .gmt)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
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
