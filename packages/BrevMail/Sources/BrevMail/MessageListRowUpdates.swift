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
import SwiftUI

/// The list as it is now, for the actions of rows that skipped its latest updates.
///
/// A row that shows nothing new is not rendered again, so its closures still hold the list from when it last was.
/// They ask here for the newest one, so an action never runs with an old folder or account.
@MainActor
final class MessageListNewest<List: View> {
    private(set) var list: List?
    private var isShown = false

    /// Called from the list's body.
    func update(_ list: List) {
        if isShown { self.list = list }
    }

    func appear(_ list: List) {
        isShown = true
        self.list = list
    }

    /// The list holds its own state, and that state holds this object. Letting go here lets both be freed.
    func disappear() {
        isShown = false
        list = nil
    }
}

/// The unread count in a list's heading.
///
/// It changes with every message opened. Kept out of the list's own values, it redraws the heading alone.
@MainActor
@Observable
final class MailListUnreadCount {
    var value: Int?
}

/// Compares two views. SwiftUI does so on the main thread; anywhere else they would count as different.
func isSameOnMainThread(_ isSame: @MainActor () -> Bool) -> Bool {
    Thread.isMainThread && MainActor.assumeIsolated(isSame)
}

/// One value a list gets from the window, and how to tell that it is still the same.
struct MailListInput<List> {
    let name: String
    let isSame: @MainActor (List, List) -> Bool

    init(_ name: String, _ isSame: @escaping @MainActor (List, List) -> Bool) {
        self.name = name
        self.isSame = isSame
    }

    static func value(_ name: String, _ value: @escaping @MainActor (List) -> some Equatable) -> Self {
        Self(name) { value($0) == value($1) }
    }

    /// For something the list calls: what it does goes through `MessageListNewest`, so only its presence counts.
    static func action(_ name: String, _ isGiven: @escaping @MainActor (List) -> Bool) -> Self {
        value(name, isGiven)
    }
}

extension Folder {
    /// Whether two folders differ in nothing but how much of their mail is unread.
    func isSame(exceptUnreadCount other: Folder) -> Bool {
        id == other.id && name == other.name && role == other.role && parentID == other.parentID
            && totalCount == other.totalCount
    }
}

extension [Folder] {
    func isSame(exceptUnreadCounts other: [Folder]) -> Bool {
        count == other.count && zip(self, other).allSatisfy { $0.isSame(exceptUnreadCount: $1) }
    }
}

extension [MailSourceSection] {
    func isSame(exceptUnreadCounts other: [MailSourceSection]) -> Bool {
        count == other.count && zip(self, other).allSatisfy {
            $0.id == $1.id && $0.account == $1.account && $0.mailbox == $1.mailbox && $0.loadError == $1.loadError
                && $0.folders.isSame(exceptUnreadCounts: $1.folders)
        }
    }
}

/// A list renders all its rows again for every change to any of them: opening one unread message did it twice over,
/// and opening the mailbox eleven times. With `.equatable()` only the rows that show something new do the work.
extension MessageListRow: Equatable {
    nonisolated static func == (lhs: MessageListRow, rhs: MessageListRow) -> Bool {
        isSameOnMainThread {
            guard lhs.header == rhs.header,
                  lhs.threadCount == rhs.threadCount,
                  lhs.isSelected == rhs.isSelected,
                  lhs.isFocusedPane == rhs.isFocusedPane,
                  lhs.isChecked == rhs.isChecked,
                  lhs.isInSelectionMode == rhs.isInSelectionMode,
                  lhs.isPinned == rhs.isPinned,
                  lhs.isThreadExpanded == rhs.isThreadExpanded,
                  lhs.showAvatar == rhs.showAvatar,
                  lhs.previewLineCount == rhs.previewLineCount,
                  lhs.isCompactWidth == rhs.isCompactWidth,
                  lhs.fontFamily == rhs.fontFamily,
                  lhs.textSize == rhs.textSize,
                  lhs.density == rhs.density,
                  lhs.showsAbsoluteArrivalTime == rhs.showsAbsoluteArrivalTime,
                  lhs.sourceContext == rhs.sourceContext,
                  lhs.accountDotColor == rhs.accountDotColor,
                  lhs.matchedAttachmentName == rhs.matchedAttachmentName,
                  lhs.signInCode == rhs.signInCode,
                  lhs.triageInsight == rhs.triageInsight,
                  lhs.isBlockedSender == rhs.isBlockedSender,
                  lhs.hasFollowUp == rhs.hasFollowUp,
                  lhs.followUpDue == rhs.followUpDue,
                  lhs.referenceDate == rhs.referenceDate,
                  lhs.clock == rhs.clock,
                  lhs.quickActions?.actions == rhs.quickActions?.actions,
                  lhs.quickActions?.isEnabled == rhs.quickActions?.isEnabled,
                  lhs.quickActions?.showsWithoutHover == rhs.quickActions?.showsWithoutHover,
                  lhs.viewportMarker?.id == rhs.viewportMarker?.id,
                  lhs.viewportMarker?.viewport === rhs.viewportMarker?.viewport
            else { return false }
            return true
        }
    }

    /// Stored properties left out above on purpose: what a row does rather than shows. The list gives them
    /// closures that go through `MessageListNewest`.
    static let uncomparedProperties: Set<String> = ["onActivate", "onToggleCheck", "onToggleThread", "onModifiedClick"]

    /// Changes when a row's time label can read differently: each day on macOS, each minute on iOS.
    static func clock(at date: Date = Date(), timeZone: TimeZone = .current) -> Int {
        #if os(macOS)
        Int(((date.timeIntervalSinceReferenceDate + Double(timeZone.secondsFromGMT(for: date))) / 86400).rounded(.down))
        #else
        Int((date.timeIntervalSinceReferenceDate / 60).rounded(.down))
        #endif
    }
}
