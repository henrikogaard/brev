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

import BrevBackend
import BrevDesign
@testable import BrevMail
import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

#if os(macOS)
import AppKit

/// macOS snapshot coverage for mega-thread window folding, partial/full reveal,
/// narrow split-pane widths, and Norwegian Bokmål count localization.
/// Set `RECORD_SNAPSHOTS=YES` to record or refresh baselines on macOS 26+.
@Suite("Mega-thread conversation snapshots")
@MainActor
struct MegaThreadConversationSnapshotTests {
    @Test(
        "mega-thread conversation renders folded, step-revealed, unfolded, and narrow Norwegian states",
        arguments: ["folded-light", "folded-dark", "step-revealed-light", "unfolded-light", "folded-narrow-nb"]
    )
    func megaThreadStates(_ variant: String) throws {
        let isDark = variant == "folded-dark"
        let isNorwegian = variant == "folded-narrow-nb"
        let theme = isDark ? BrevTheme.graphite : .brevPaper
        let width: CGFloat = isNorwegian ? 420 : 760
        let height: CGFloat = 460
        let suiteName = "MegaThreadConversationSnapshotTests.mac.\(variant)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: MailboxViewPreferenceKey.useRichRenderer)
        defaults.set(MailboxThreadOrder.oldestFirst.rawValue, forKey: MailboxViewPreferenceKey.threadMessageOrder)

        let headers = Self.makeMegaThreadHeaders(count: 80)
        let source = MailSourceID(accountID: "work", mailboxID: "work")
        let navigation = MailNavigationState(
            selectedSourceID: source,
            selectedFolderID: "inbox",
            selectedMessageID: nil,
            currentFolderHeaders: headers
        )

        let revealedExtra = variant == "step-revealed-light" ? ThreadConversationWindowPolicy.revealStepCount : 0
        let unfoldAll = variant == "unfolded-light"

        let view = ThreadConversationView(
            threadHeaders: headers,
            backend: MockBackend(),
            sourceID: source,
            navigation: navigation,
            showsAvatars: false,
            autoScrollsToExpandedMessage: false,
            dateTextProvider: { _ in isNorwegian ? "4. sep. 14:20" : "Sep 4, 14:20" },
            quickReplyFooter: nil,
            initialRevealedMegaThreadExtraCount: revealedExtra,
            initialUnfoldAllMegaThreadCards: unfoldAll
        )
        .frame(width: width, height: height)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.locale, Locale(identifier: isNorwegian ? "nb_NO" : "en_US"))
        .htmlBodyRenderTarget(.staticSnapshot)
        .defaultAppStorage(defaults)

        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        host.view.frame = CGRect(x: 0, y: 0, width: width, height: height)

        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: width, height: height)),
            named: variant,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    private static func makeMegaThreadHeaders(count: Int) -> [MessageHeader] {
        let participants = [
            Correspondent(name: "Sigrid Moen", email: "sigrid@example.org"),
            Correspondent(name: "Daniel Reyes", email: "daniel@example.org"),
            Correspondent(name: "Maya Okafor", email: "maya@example.org")
        ]
        return (0 ..< count).map { index in
            let sender = participants[index % participants.count]
            return MessageHeader(
                id: String(format: "m-%03d", index + 1),
                threadID: "thread-mega",
                folderID: "inbox",
                from: sender,
                to: [Correspondent(name: "Release Team", email: "release@example.org")],
                subject: "Release checklist and rollout coordination",
                snippet: "Checkpoint #\(index + 1): verified staging telemetry and database indices.",
                date: Date(timeIntervalSince1970: 1_780_000_000 + Double(index) * 600),
                isRead: index < count - 2
            )
        }
    }
}
#endif

#if os(iOS)
import UIKit

/// iOS snapshot coverage for mega-thread window folding, partial/full reveal,
/// narrow 320 pt accessibility layout, and Norwegian Bokmål count localization.
/// Set `RECORD_SNAPSHOTS=YES` (or `TEST_RUNNER_RECORD_SNAPSHOTS=YES`) to record.
@Suite("Mega-thread conversation snapshots")
@MainActor
struct MegaThreadConversationSnapshotTests {
    @Test(
        "mega-thread phone reader renders folded, step-revealed, unfolded, narrow AX3, and Norwegian states",
        arguments: ["folded-light", "folded-dark", "step-revealed-light", "unfolded-light", "narrow-ax3", "folded-nb"]
    )
    func megaThreadPhoneStates(_ variant: String) throws {
        let isDark = variant == "folded-dark"
        let isNorwegian = variant == "folded-nb"
        let isNarrowAX3 = variant == "narrow-ax3"
        let theme = isDark ? BrevTheme.graphite : .brevPaper
        let width: CGFloat = isNarrowAX3 ? 320 : 390
        let height: CGFloat = isNarrowAX3 ? 960 : 520

        let suiteName = "MegaThreadConversationSnapshotTests.ios.\(variant)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: MailboxViewPreferenceKey.useRichRenderer)
        defaults.set(MailboxThreadOrder.oldestFirst.rawValue, forKey: MailboxViewPreferenceKey.threadMessageOrder)

        let headers = Self.makeMegaThreadHeaders(count: 80)
        let source = MailSourceID(accountID: "work", mailboxID: "work")
        let navigation = MailNavigationState(
            selectedSourceID: source,
            selectedFolderID: "inbox",
            selectedMessageID: nil,
            currentFolderHeaders: headers
        )

        let revealedExtra = variant == "step-revealed-light" ? ThreadConversationWindowPolicy.revealStepCount : 0
        let unfoldAll = variant == "unfolded-light"

        let view = ThreadConversationView(
            threadHeaders: headers,
            backend: MockBackend(),
            sourceID: source,
            navigation: navigation,
            showsAvatars: false,
            autoScrollsToExpandedMessage: false,
            dateTextProvider: { _ in "14:20" },
            quickReplyFooter: nil,
            initialRevealedMegaThreadExtraCount: revealedExtra,
            initialUnfoldAllMegaThreadCards: unfoldAll
        )
        .frame(width: width, height: height)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, isDark ? .dark : .light)
        .environment(\.locale, Locale(identifier: isNorwegian ? "nb_NO" : "en_US"))
        .dynamicTypeSize(isNarrowAX3 ? .accessibility3 : .large)
        .htmlBodyRenderTarget(.staticSnapshot)
        .defaultAppStorage(defaults)

        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = isDark ? .dark : .light
        host.view.backgroundColor = .clear
        host.view.frame = CGRect(x: 0, y: 0, width: width, height: height)

        assertSnapshot(
            of: host,
            as: .image(size: CGSize(width: width, height: height), traits: .init(displayScale: 2)),
            named: "phone-\(variant)",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    private static func makeMegaThreadHeaders(count: Int) -> [MessageHeader] {
        let participants = [
            Correspondent(name: "Sigrid Moen", email: "sigrid@example.org"),
            Correspondent(name: "Daniel Reyes", email: "daniel@example.org"),
            Correspondent(name: "Maya Okafor", email: "maya@example.org")
        ]
        return (0 ..< count).map { index in
            let sender = participants[index % participants.count]
            return MessageHeader(
                id: String(format: "m-%03d", index + 1),
                threadID: "thread-mega",
                folderID: "inbox",
                from: sender,
                to: [Correspondent(name: "Release Team", email: "release@example.org")],
                subject: "Release checklist and rollout coordination",
                snippet: "Checkpoint #\(index + 1): verified staging telemetry and database indices.",
                date: Date(timeIntervalSince1970: 1_780_000_000 + Double(index) * 600),
                isRead: index < count - 2
            )
        }
    }
}
#endif
