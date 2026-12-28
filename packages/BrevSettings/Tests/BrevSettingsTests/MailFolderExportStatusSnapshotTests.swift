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
@testable import BrevSettings
import BrevThemes
import SwiftUI
import Testing

@Suite("Folder export feedback snapshots", .serialized)
@MainActor
struct MailFolderExportStatusSnapshotTests {
    @Test("an export says how it went and what can be done about it", arguments: ["light", "dark"])
    func settled(_ mode: String) async throws {
        let states: [MailFolderExportState] = [
            .completed(URL(fileURLWithPath: "/tmp/Inbox.mbox"), 120),
            .failed("The connection was lost. Try again."),
            .cancelled,
        ]
        let view = VStack(spacing: 12) {
            ForEach(states.indices, id: \.self) {
                MailFolderExportStatusView(state: states[$0], sourceTitle: "Inbox · Work", onCancel: {}, onDismiss: {})
            }
        }
        .padding(16)
        .frame(width: 640)
        let image = try await LoadedSettingsImage.capture(
            MacSettingsFixture.host(view, theme: mode == "dark" ? .brevMonoDark : .brevMonoLight),
            size: CGSize(width: 640, height: 250), showing: "Show in Finder"
        )
        LoadedSettingsImage.assert(image, named: mode, testName: #function)
    }
}
#endif
