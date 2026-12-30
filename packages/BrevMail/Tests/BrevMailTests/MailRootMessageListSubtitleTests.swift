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

@testable import BrevMail
import Foundation
import Testing

/// The phone list title is the navigation title; the unread count moves to its subtitle
/// (audit L5).
@Suite("Message list subtitle")
struct MailRootMessageListSubtitleTests {
    @Test("the subtitle is the unread count")
    func subtitleIsUnreadCount() {
        // Catalogs are not compiled under `swift test`, so the English key is what resolves.
        #expect(MailRootMessageListTitlePolicy.subtitle(unreadCount: 5) == "5 unread")
    }

    @Test("the subtitle is absent without unread mail")
    func subtitleAbsentWithoutUnread() {
        #expect(MailRootMessageListTitlePolicy.subtitle(unreadCount: nil) == nil)
        #expect(MailRootMessageListTitlePolicy.subtitle(unreadCount: 0) == nil)
    }

    @Test("A narrow native subtitle keeps the unread count ahead of a long account name")
    func compactSubtitle() throws {
        let account = "Studio North (Work)"
        let unread = try #require(MailRootMessageListTitlePolicy.subtitle(unreadCount: 11))
        #expect(MailRootMessageListTitlePolicy.subtitle(context: account, unreadCount: 11, unreadFirst: true)
            == "\(unread) · \(account)")
        #expect(MailRootMessageListTitlePolicy.subtitle(context: account, unreadCount: 0, unreadFirst: true) == account)
        #expect(MailRootMessageListTitlePolicy.subtitle(context: account, unreadCount: 11)
            == "\(account) · \(unread)")
    }

    @Test("Compact accessibility heading keeps UIKit-safe 64 pt width and scales localized titles cleanly")
    func compactHeadingSizingPolicy() {
        #expect(MailRootMessageListTitlePolicy.compactHeadingMaxWidth(
            isAccessibilitySize: false, isVerticalSplit: false
        ) == nil)
        #expect(MailRootMessageListTitlePolicy.compactHeadingMaxWidth(
            isAccessibilitySize: true, isVerticalSplit: false
        ) == 64)
        #expect(MailRootMessageListTitlePolicy.compactHeadingMaxWidth(
            isAccessibilitySize: false, isVerticalSplit: true
        ) == 72)
        #expect(MailRootMessageListTitlePolicy.compactHeadingMaxWidth(
            isAccessibilitySize: true, isVerticalSplit: true
        ) == 64)
        #expect(MailRootMessageListTitlePolicy.compactHeadingTitleMinimumScaleFactor == 0.72)
    }

    @Test("With one button left at the trailing edge, large text gets the space Back and Search leave", arguments: [
        (320, 64), (390, 134), (440, 184), (600, 200)
    ] as [(CGFloat, CGFloat)])
    func roomyAccessibilityHeading(container: CGFloat, expected: CGFloat) {
        #expect(MailRootMessageListTitlePolicy.compactHeadingMaxWidth(
            isAccessibilitySize: true, isVerticalSplit: false, roomyContainerWidth: container
        ) == expected)
        #expect(MailRootMessageListTitlePolicy.compactHeadingMaxWidth(
            isAccessibilitySize: true, isVerticalSplit: true, roomyContainerWidth: container
        ) == 64)
    }

    @Test("An unfolded phone still uses the compact toolbar budget at regular width")
    func unfoldedToolbar() {
        #expect(!MailRootMessageListTitlePolicy.measuresListColumn(
            regularWidth: true, accessibilitySize: true, unfolded: true
        ))
        #expect(MailRootMessageListTitlePolicy.measuresListColumn(
            regularWidth: true, accessibilitySize: true, unfolded: false
        ))
        #expect(!MailRootMessageListTitlePolicy.measuresListColumn(
            regularWidth: false, accessibilitySize: true, unfolded: false
        ))
        #expect(!MailRootMessageListTitlePolicy.measuresListColumn(
            regularWidth: true, accessibilitySize: false, unfolded: false
        ))
    }

    @Test("Regular accessibility headings use the list column and reserve room for Compose", arguments: [
        (280, 64, 104), (320, 96, 144), (340, 116, 164), (460, 200, 200)
    ] as [(CGFloat, CGFloat, CGFloat)])
    func regularHeading(column: CGFloat, withCompose: CGFloat, withoutCompose: CGFloat) {
        #expect(MailRootMessageListTitlePolicy.regularAccessibilityHeadingWidth(
            columnWidth: column, showsCompose: true
        ) == withCompose)
        #expect(MailRootMessageListTitlePolicy.regularAccessibilityHeadingWidth(
            columnWidth: column, showsCompose: false
        ) == withoutCompose)
    }
}
