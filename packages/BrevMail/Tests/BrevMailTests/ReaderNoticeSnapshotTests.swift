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
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What can stand above a message. A card carries something of its own, a
/// notice tells or offers something. The message and the conversation reader
/// share them, so their pictures are kept together.
@Suite("Reader notice snapshots", .serialized)
@MainActor
struct ReaderNoticeSnapshotTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = .gmt
        return calendar
    }()

    private static let day = calendar.date(from: DateComponents(year: 2026, month: 6, day: 4)) ?? .distantPast

    private static func meeting(_ title: String, hours: ClosedRange<Double>, place: String?) -> CalendarEvent {
        CalendarEvent(
            id: "meeting",
            title: title,
            start: day.addingTimeInterval(hours.lowerBound * 3600),
            end: day.addingTimeInterval(hours.upperBound * 3600),
            location: place,
            organizer: Correspondent(name: "Alex Rivera", email: "alex@example.org")
        )
    }

    @Test("an invitation shows its day, what was answered and what went wrong")
    func invitations() {
        snapshot("invitations") {
            CalendarInviteCard(
                event: Self.meeting("Budget meeting", hours: 13 ... 14, place: "Meeting room 2"),
                calendar: Self.calendar,
                onAnswer: { _ in }
            )
            CalendarInviteCard(
                event: Self.meeting("Design review", hours: 9 ... 9.5, place: nil),
                calendar: Self.calendar,
                showsAnswerButtons: false,
                confirmation: CalendarInviteResponsePresentation.confirmationStatus(
                    for: .accepted, reconciliation: .updated(sourceName: "Work")
                ),
                eventLink: URL(string: "brev://event?id=1"),
                onAnswer: { _ in }
            )
            CalendarInviteCard(
                event: Self.meeting("Lunch with the team", hours: 12 ... 13, place: nil),
                calendar: Self.calendar,
                problem: "Couldn't send your answer. This mailbox is full.",
                onAnswer: { _ in }
            )
        }
    }

    @Test("the notices above a message look the same")
    func notices() {
        snapshot("notices") {
            BlockedImagesNotice(
                report: MessageRemoteContentAssetReport(assetCount: 4, likelyTrackerCount: 2, hosts: ["cdn.example.org"]),
                senderEmail: "news@example.org",
                onLoad: {},
                onAlwaysLoad: { _ in }
            )
            ReadReceiptRequestNotice(status: .pending, onSend: {}, onDecline: {})
            ReadReceiptRequestNotice(status: .failed, onSend: {}, onDecline: {})
            MessageSecurityNotice(state: .signed(state: .verified(signer: "Alex Rivera")))
            MessageSecurityNotice(state: .signed(state: .failed(reason: "digest mismatch")))
            MessageSecurityNotice(state: .encrypted)
        }
    }

    @Test("your own note stands above the message")
    func note() {
        let id = SourceMessageID(sourceID: MailSourceID(accountID: "work", mailboxID: "work"), messageID: "m1")
        snapshot("note") {
            MessageNoteCard(
                note: LocalMessageNote(
                    messageID: id,
                    body: "Ask Alex about the numbers for April before I answer. The meeting is on Thursday.",
                    createdAt: Self.day,
                    updatedAt: Self.day
                ),
                onEdit: {}
            )
        }
    }

    /// Draws the parts below each other in one light and one dark theme. On
    /// iPhone the large text size comes in addition.
    private func snapshot(
        _ name: String,
        testName: String = #function,
        @ViewBuilder _ content: () -> some View
    ) {
        #if os(macOS)
        draw(name + "-light", theme: .brevMonoLight, width: 640, testName: testName, content)
        draw(name + "-dark", theme: .brevMonoDark, width: 640, testName: testName, content)
        #else
        draw("phone-" + name + "-light", theme: .brevMonoLight, width: 390, testName: testName, content)
        draw("phone-" + name + "-dark", theme: .brevMonoDark, width: 390, testName: testName, content)
        draw(
            "phone-" + name + "-ax3", theme: .brevMonoLight, width: 390, typeSize: .accessibility3,
            testName: testName, content
        )
        #endif
    }

    private func draw(
        _ name: String,
        theme base: BrevTheme,
        width: CGFloat,
        typeSize: DynamicTypeSize = .large,
        testName: String,
        @ViewBuilder _ content: () -> some View
    ) {
        let theme = base.withActionAccent
        let isDark = theme.mode == .dark
        let isRecording = ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES"
        let view = VStack(alignment: .leading, spacing: BrevSpacing.md, content: content)
            .padding(BrevSpacing.lg)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
            .tint(theme.accent.color)
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.dynamicTypeSize, typeSize)
            .environment(\.locale, Locale(identifier: "en_US"))
        #if os(macOS)
        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: host.view.fittingSize),
            named: name,
            record: isRecording ? .all : nil,
            testName: testName
        )
        #else
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = isDark ? .dark : .light
        let size = host.sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        assertSnapshot(
            of: host,
            as: .image(size: size, traits: .init(displayScale: 2)),
            named: name,
            record: isRecording ? .all : nil,
            testName: testName
        )
        #endif
    }
}
