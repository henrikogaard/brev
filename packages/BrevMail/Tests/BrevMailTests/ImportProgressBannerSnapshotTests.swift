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

#if os(iOS)
import BrevBackend
import BrevDesign
@testable import BrevMail
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing
import UIKit

/// The notice above the message list on iPhone and iPad: what went wrong, or how far a download has come.
@Suite("ImportProgressBanner snapshots", .serialized)
@MainActor
struct ImportProgressBannerSnapshotTests {
    @Test("the notices above the message list look like every other notice")
    func notices() {
        draw("light", theme: .brevPaper)
        draw("dark", theme: .graphite)
        draw("ax3", theme: .brevPaper, typeSize: .accessibility3)
    }

    private func health(_ state: SyncHealthState, problem: String? = nil) -> AccountSyncHealth {
        AccountSyncHealth(
            sourceID: MailSourceID(accountID: "acct", mailboxID: "mbox"),
            state: state,
            lastSuccessfulSyncAt: Date(timeIntervalSince1970: 1_790_000_000),
            lastErrorDescription: problem,
            indexStatus: .ready(messageCount: 8),
            cacheSizeBytes: 2048,
            pendingMutationCount: 0
        )
    }

    private func notice(_ change: (MailRootStatusBannerState) -> Void) -> some View {
        let state = MailRootStatusBannerState()
        change(state)
        return MailRootTopChromeStatusRail(statusBannerState: state, monitor: NetworkReachabilityMonitor())
    }

    private func draw(_ name: String, theme base: BrevTheme, typeSize: DynamicTypeSize = .large) {
        let theme = base.withActionAccent
        let isDark = theme.mode == .dark
        let view = VStack(spacing: BrevSpacing.sm) {
            notice {
                $0.setRootStatus(MailRootStatus(
                    message: "Couldn't move 3 messages. The server didn't answer.", actionTitle: "Try Again"
                ))
            }
            notice { $0.setImportSyncHealth(health(.authenticationRequired)) }
            notice { $0.setImportSyncHealth(health(.providerError, problem: "The server closed the connection.")) }
            notice {
                $0.setImportSyncHealth(health(.healthy))
                $0.setSyncProgress(MailSyncProgress(completed: 2, total: 5))
            }
        }
        .padding(.vertical, BrevSpacing.md)
        .frame(width: 390)
        .fixedSize(horizontal: false, vertical: true)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .tint(theme.accent.color)
        .environment(\.dynamicTypeSize, typeSize)
        .environment(\.locale, Locale(identifier: "en_US"))
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = isDark ? .dark : .light
        let size = host.sizeThatFits(in: CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude))
        assertSnapshot(
            of: host,
            as: .image(size: size, traits: .init(displayScale: 2)),
            named: name,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil,
            testName: "notices"
        )
    }
}
#endif
