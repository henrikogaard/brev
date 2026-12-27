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
@testable import BrevMail
import BrevThemes
import SwiftUI
import Testing
import UIKit

/// The pushed iPhone reader's reply field and the keyboard while the bar is
/// disabled: an earlier reply is still being sent, or mail is refreshing.
@Suite("Reader quick reply focus on iOS", .serialized)
@MainActor
struct ReaderQuickReplyFocusIOSTests {
    @Test("Reply tapped while the bar is disabled opens the field, which takes the keyboard later")
    func opensWhileDisabled() async throws {
        try await withBar(isDisabled: true) { state, disclosure, window in
            disclosure.open()
            try await settle()
            #expect(replyField(in: window) != nil, "Reply must always do something")
            #expect(!hasKeyboard(in: window))

            state.isDisabled = false
            #expect(try await becomesTrue { hasKeyboard(in: window) })
        }
    }

    @Test("a refresh under the empty field neither folds it away nor keeps the keyboard")
    func staysOpenThroughRefresh() async throws {
        try await withBar(isDisabled: false) { state, disclosure, window in
            disclosure.open()
            try #require(try await becomesTrue { hasKeyboard(in: window) })

            state.isDisabled = true
            try await settle()
            #expect(disclosure.isOpen)
            #expect(replyField(in: window) != nil)

            state.isDisabled = false
            #expect(try await becomesTrue { hasKeyboard(in: window) })
        }
    }

    @Test("a field the user has left stays closed when the bar is enabled again")
    func staysClosedAfterLeaving() async throws {
        try await withBar(isDisabled: true) { state, disclosure, window in
            disclosure.open()
            try await settle()
            disclosure.close()
            state.isDisabled = false
            try await settle()
            #expect(replyField(in: window) == nil)
            #expect(!hasKeyboard(in: window))
        }
    }

    private func withBar(
        isDisabled: Bool,
        _ body: (ReplyBarState, ReaderQuickReplyDisclosure, UIWindow) async throws -> Void
    ) async throws {
        let state = ReplyBarState(isDisabled: isDisabled)
        let disclosure = ReaderQuickReplyDisclosure()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIHostingController(rootView: ReplyBarProbe(state: state, disclosure: disclosure))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await settle()
        try await body(state, disclosure, window)
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(400))
    }

    private func becomesTrue(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(25))
        }
        return true
    }

    private func replyField(in window: UIWindow) -> UIView? {
        var queue: [UIView] = [window]
        while let view = queue.popLast() {
            if view is UITextView || view is UITextField { return view }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    private func hasKeyboard(in window: UIWindow) -> Bool {
        replyField(in: window)?.isFirstResponder == true
    }
}

@Observable
@MainActor
private final class ReplyBarState {
    var isDisabled: Bool
    var draft = ""

    init(isDisabled: Bool) {
        self.isDisabled = isDisabled
    }
}

private struct ReplyBarProbe: View {
    @Bindable var state: ReplyBarState
    let disclosure: ReaderQuickReplyDisclosure

    var body: some View {
        VStack {
            Spacer()
            ReaderQuickReplyBar(
                targetID: "message",
                recipientName: "Kari",
                onSend: { _ in true },
                onExpand: { _ in },
                isDisabled: state.isDisabled,
                disclosure: disclosure,
                draft: $state.draft
            )
        }
        .brevTheme(.brevPaper)
    }
}
#endif
