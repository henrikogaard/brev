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

@Suite("Compose focus policy")
struct ComposeFocusPolicyTests {
    @Test("a new message focuses To")
    func newMessageFocusesTo() {
        #expect(ComposeFocusPolicy.initialField(hasRecipients: false, hasSubject: false) == .to)
    }

    @Test("a forward with no recipient focuses To")
    func forwardFocusesTo() {
        #expect(ComposeFocusPolicy.initialField(hasRecipients: false, hasSubject: true) == .to)
    }

    @Test("a reply, with recipient and subject filled in, focuses the body")
    func replyFocusesBody() {
        #expect(ComposeFocusPolicy.initialField(hasRecipients: true, hasSubject: true) == .body)
    }

    @Test("a mailto: link with recipients but no subject focuses Subject")
    func recipientsWithoutSubjectFocusSubject() {
        #expect(ComposeFocusPolicy.initialField(hasRecipients: true, hasSubject: false) == .subject)
    }

    @Test("Return in To, Cc and Bcc moves to the next visible field, then Subject, then body")
    func returnChainsFields() {
        #expect(ComposeFocusPolicy.field(after: .to, isCcVisible: false, isBccVisible: false) == .subject)
        #expect(ComposeFocusPolicy.field(after: .to, isCcVisible: true, isBccVisible: true) == .cc)
        #expect(ComposeFocusPolicy.field(after: .cc, isCcVisible: true, isBccVisible: true) == .bcc)
        #expect(ComposeFocusPolicy.field(after: .cc, isCcVisible: true, isBccVisible: false) == .subject)
        #expect(ComposeFocusPolicy.field(after: .bcc, isCcVisible: true, isBccVisible: true) == .subject)
        #expect(ComposeFocusPolicy.field(after: .subject, isCcVisible: false, isBccVisible: false) == .body)
        #expect(ComposeFocusPolicy.field(after: .body, isCcVisible: false, isBccVisible: false) == nil)
    }

    @Test("a reply with the quote below puts the caret at the top of the typing zone")
    func caretAboveBottomQuote() {
        let marker = "On Jan 1, Ada wrote:"
        let body = "\n\n\(marker)\n> hi" as NSString
        let range = ComposeFocusPolicy.initialBodySelection(
            in: body,
            quoteProtection: ComposeQuoteProtection(marker: marker, edge: .bottom)
        )
        #expect(range == NSRange(location: 0, length: 0))
    }

    @Test("a reply with the quote above puts the caret right after the quote")
    func caretBelowTopQuote() {
        let marker = "On Jan 1, Ada wrote:"
        let body = "\(marker)\n> hi\n\n" as NSString
        let range = ComposeFocusPolicy.initialBodySelection(
            in: body,
            quoteProtection: ComposeQuoteProtection(marker: marker, edge: .top)
        )
        #expect(range == NSRange(location: ("\(marker)\n> hi" as NSString).length, length: 0))
    }

    @Test("without a quote the caret goes to the end of existing text")
    func caretAtEndWithoutQuote() {
        let body = "Draft text" as NSString
        let range = ComposeFocusPolicy.initialBodySelection(in: body, quoteProtection: nil)
        #expect(range == NSRange(location: body.length, length: 0))
    }

    @Test("initial focus waits until presentation settles, restoration finishes, and nothing else holds focus")
    func initialFocusReadinessGate() {
        #expect(
            ComposeFocusPolicy.canApplyInitialFocus(
                hasAppliedInitialFocus: false,
                isPresentationSettled: true,
                isRestorationBlockingWork: false,
                hasExistingFocus: false
            )
        )
        #expect(
            !ComposeFocusPolicy.canApplyInitialFocus(
                hasAppliedInitialFocus: false,
                isPresentationSettled: false,
                isRestorationBlockingWork: false,
                hasExistingFocus: false
            )
        )
        #expect(
            !ComposeFocusPolicy.canApplyInitialFocus(
                hasAppliedInitialFocus: false,
                isPresentationSettled: true,
                isRestorationBlockingWork: true,
                hasExistingFocus: false
            )
        )
        #expect(
            !ComposeFocusPolicy.canApplyInitialFocus(
                hasAppliedInitialFocus: true,
                isPresentationSettled: true,
                isRestorationBlockingWork: false,
                hasExistingFocus: false
            )
        )
        #expect(
            !ComposeFocusPolicy.canApplyInitialFocus(
                hasAppliedInitialFocus: false,
                isPresentationSettled: true,
                isRestorationBlockingWork: false,
                hasExistingFocus: true
            )
        )
    }
}

#if os(iOS)
import BrevBackend
import BrevThemes
import SwiftUI
import UIKit

/// Verifies that iOS Compose waits for its modal sheet presentation transition
/// to complete before applying initial focus, preventing a lock-order inversion
/// between `UIKeyboardSceneDelegate` (`CA::Transaction` -> `ViewGraph`) and
/// `com.apple.SwiftUI.AsyncRenderer` (`ViewGraph` -> `SDFLayer` `CA::Transaction`).
@Suite("Compose sheet initial focus lifecycle", .serialized)
@MainActor
struct ComposeSheetInitialFocusTests {
    @Test("new message waits for an active sheet presentation transition to finish before applying initial focus")
    func newMessageWaitsForSheetPresentationCompletion() async throws {
        let backend = MockBackend(supportsScheduledSend: false)
        let defaultsSuite = "ComposeSheetInitialFocusTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }

        let box = MountedComposeBox()
        var compose = ComposeView(
            backend: backend,
            from: Correspondent(name: backend.account.displayName, email: backend.account.emailAddress),
            senderOptions: [],
            recoveryDefaults: defaults,
            openDrafts: ComposeOpenDrafts()
        )
        compose.inspection = { [weak box] view in box?.mounted = view }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let container = SimulatedSheetPresentationContainer()
        window.rootViewController = container
        window.makeKeyAndVisible()

        let sheetController = UIHostingController(rootView: compose.brevTheme(.brevPaper))
        container.beginSheetPresentation(of: sheetController, size: window.bounds.size)
        defer {
            window.endEditing(true)
            container.tearDownSheet(sheetController)
            window.isHidden = true
            window.rootViewController = nil
        }

        // Advance past the old 450 ms timer while the sheet appearance transition is still in flight
        // (`beginAppearanceTransition` has run, `endAppearanceTransition` / `viewDidAppear` has not).
        await Self.pumpMainRunLoop(for: 0.55, layingOut: window)
        #expect(box.mounted != nil, "ComposeView should be mounted during sheet presentation")
        #expect(
            box.mounted?.lastRequestedFocusField == nil,
            "Compose requested initial focus (\(String(describing: box.mounted?.lastRequestedFocusField))) before sheet presentation completed (viewDidAppear)"
        )

        // Complete the sheet presentation transition (`endAppearanceTransition` -> `viewDidAppear`).
        container.finishSheetPresentation(of: sheetController)
        let appliedAfterPresentation = await Self.waitUntil(timeout: 1.0, layingOut: window) {
            box.mounted?.lastRequestedFocusField == .to
        }
        #expect(appliedAfterPresentation, "Compose did not focus To after sheet presentation completed")
    }

    @Test("reply compose defers body focus request until the sheet presentation transition completes")
    func replyDefersBodyFocusUntilSheetPresentationCompletes() async throws {
        let backend = MockBackend(supportsScheduledSend: false)
        let defaultsSuite = "ComposeSheetInitialFocusReplyTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }

        let original = MessageHeader(
            id: "reply-focus-1",
            threadID: "thread-focus-1",
            folderID: "inbox",
            from: Correspondent(name: "Jonas Ryland", email: "jonas@example.org"),
            to: [Correspondent(email: backend.account.emailAddress)],
            subject: "Hytte weekend in Hemsedal",
            snippet: "Count me in.",
            date: Date(timeIntervalSince1970: 1_779_960_600),
            isRead: true,
            isFlagged: false
        )
        let box = MountedComposeBox()
        var compose = ComposeView(
            backend: backend,
            from: Correspondent(name: backend.account.displayName, email: backend.account.emailAddress),
            senderOptions: [],
            replyingTo: original,
            recoveryDefaults: defaults,
            openDrafts: ComposeOpenDrafts()
        )
        compose.inspection = { [weak box] view in box?.mounted = view }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let container = SimulatedSheetPresentationContainer()
        window.rootViewController = container
        window.makeKeyAndVisible()

        let sheetController = UIHostingController(rootView: compose.brevTheme(.brevPaper))
        container.beginSheetPresentation(of: sheetController, size: window.bounds.size)
        defer {
            window.endEditing(true)
            container.tearDownSheet(sheetController)
            window.isHidden = true
            window.rootViewController = nil
        }

        await Self.pumpMainRunLoop(for: 0.55, layingOut: window)
        #expect(box.mounted != nil, "Reply ComposeView should be mounted during sheet presentation")
        #expect(
            box.mounted?.lastRequestedFocusField == nil,
            "Reply compose requested focus (\(String(describing: box.mounted?.lastRequestedFocusField))) before sheet presentation completed (viewDidAppear)"
        )

        container.finishSheetPresentation(of: sheetController)
        let focusedBodyAfterPresentation = await Self.waitUntil(timeout: 1.0, layingOut: window) {
            box.mounted?.lastRequestedFocusField == .body
        }
        #expect(focusedBodyAfterPresentation, "Reply compose did not request body focus after presentation completed")
    }

    private static func pumpMainRunLoop(for seconds: TimeInterval, layingOut view: UIView) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.015))
            await Task.yield()
        }
    }

    private static func waitUntil(
        timeout: TimeInterval,
        layingOut view: UIView,
        condition: () -> Bool
    ) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.015))
            await Task.yield()
            if condition() { return true }
        }
        return condition()
    }
}

@MainActor
private final class MountedComposeBox {
    var mounted: ComposeView?
}

/// Drives UIKit's exact two-phase modal sheet appearance lifecycle
/// (`beginAppearanceTransition(true, animated: true)` while sliding up, then
/// `endAppearanceTransition()` when the sheet finishes presenting) inside a
/// scene-less SwiftPM test window.
@MainActor
private final class SimulatedSheetPresentationContainer: UIViewController {
    private var hasFinishedPresenting = false

    override var shouldAutomaticallyForwardAppearanceMethods: Bool { false }

    func beginSheetPresentation(of child: UIViewController, size: CGSize) {
        loadViewIfNeeded()
        view.frame = CGRect(origin: .zero, size: size)
        addChild(child)
        child.beginAppearanceTransition(true, animated: true)
        child.view.frame = CGRect(origin: .zero, size: size)
        view.addSubview(child.view)
        child.view.layoutIfNeeded()
        child.didMove(toParent: self)
    }

    func finishSheetPresentation(of child: UIViewController) {
        guard !hasFinishedPresenting else { return }
        hasFinishedPresenting = true
        child.endAppearanceTransition()
    }

    func tearDownSheet(_ child: UIViewController) {
        if !hasFinishedPresenting {
            hasFinishedPresenting = true
            child.beginAppearanceTransition(false, animated: false)
            child.endAppearanceTransition()
        }
        child.willMove(toParent: nil)
        child.view.removeFromSuperview()
        child.removeFromParent()
    }
}
#endif
