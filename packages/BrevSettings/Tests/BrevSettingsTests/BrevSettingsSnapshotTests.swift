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
@testable import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

/// Forms Settings opens on iPhone and iPad.
@Suite("BrevSettings snapshots")
struct BrevSettingsSnapshotTests {
    @Test("DAV connect sheet renders a failed submission's server error")
    @MainActor
    func davConnectSheetRendersSubmissionError() throws {
        let view = PIMSourceConnectSheet(
            title: PIMSourceSetupCopy.davTitle,
            submitTitle: PIMSourceSetupCopy.connectAndSync,
            showsEndpointFields: true,
            isSubmitting: false,
            connectError: "The server rejected these credentials. Check the username and password.",
            didAttemptSubmit: true,
            onSubmit: { _ in true }
        )
        .frame(width: 420, height: 760)
        .background(BrevTheme.brevPaper.bgPrimary.color)
        .brevTheme(.brevPaper)

        let host = UIHostingController(rootView: view)
        host.view.backgroundColor = .clear

        assertSnapshot(
            of: host,
            as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
            named: "submission-error",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }
}
#endif
