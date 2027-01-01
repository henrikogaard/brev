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
@testable import BrevMail
import BrevThemes
import SwiftUI
import Testing

@Suite("MacMailAuxiliaryWindowConfiguration")
struct MacMailAuxiliaryWindowConfigurationTests {
    @Test("Command-Return reaches a detached composer's toolbar with Caps Lock off or on", arguments: [
        false, true
    ], [NSEvent.ModifierFlags.command, [.command, .capsLock]])
    @MainActor
    func composeAcceleratorReachesToolbar(fieldFocus: Bool, modifiers: NSEvent.ModifierFlags) throws {
        var invocations = 0
        let fixture = ComposeAcceleratorFixture { invocations += 1 }
        let window = fixture.window
        defer { window.close() }
        #expect(window.toolbar?.items.contains { $0.itemIdentifier == MacComposeToolbarItemIdentifier.send } == true)
        let responder: NSView = fieldFocus ? NSTextField() : NSTextView()
        fixture.host.view.addSubview(responder)
        #expect(window.makeFirstResponder(responder))
        #expect(window.firstResponder is NSTextView)

        #expect(try window.performKeyEquivalent(with: fixture.event(modifiers: modifiers)))
        #expect(invocations == 1)
    }

    @Test("compose accelerator rejects other modifier combinations", arguments: [
        NSEvent.ModifierFlags(), .shift, .option, .control,
        [.command, .shift], [.command, .option], [.command, .control], [.command, .function],
        .capsLock, [.command, .capsLock, .shift], [.command, .capsLock, .option],
        [.command, .capsLock, .control], [.command, .capsLock, .function]
    ])
    @MainActor
    func composeAcceleratorRejectsModifiers(modifiers: NSEvent.ModifierFlags) throws {
        var invocations = 0
        let fixture = ComposeAcceleratorFixture { invocations += 1 }
        defer { fixture.window.close() }

        #expect(try !fixture.window.performKeyEquivalent(with: fixture.event(modifiers: modifiers)))
        #expect(invocations == 0)
    }

    @Test("compose accelerator leaves other keys and key-up events unhandled", arguments: [
        NSEvent.ModifierFlags.command, [.command, .capsLock]
    ])
    @MainActor
    func composeAcceleratorRejectsOtherKeys(modifiers: NSEvent.ModifierFlags) throws {
        var invocations = 0
        let fixture = ComposeAcceleratorFixture { invocations += 1 }
        defer { fixture.window.close() }

        for keyCode: UInt16 in [0, 48, 53, 76] {
            #expect(try !fixture.window.performKeyEquivalent(with: fixture.event(modifiers: modifiers, keyCode: keyCode)))
        }
        #expect(try !fixture.window.performKeyEquivalent(with: fixture.event(modifiers: modifiers, type: .keyUp)))
        #expect(invocations == 0)
    }

    @Test("compose accelerator consumes auto-repeat without sending or cancelling twice")
    @MainActor
    func composeAcceleratorIgnoresAutoRepeat() throws {
        var invocations = 0
        let fixture = ComposeAcceleratorFixture { invocations += 1 }
        defer { fixture.window.close() }

        #expect(try fixture.window.performKeyEquivalent(with: fixture.event()))
        for _ in 0 ..< 3 {
            #expect(try fixture.window.performKeyEquivalent(with: fixture.event(isRepeat: true)))
        }
        #expect(invocations == 1)
        // A fresh press must still reach Cancel Send when undo-send is pending.
        #expect(try fixture.window.performKeyEquivalent(with: fixture.event(timestamp: 2)))
        #expect(invocations == 2)
    }

    @Test("disabled compose actions do not fall through and bridge updates restore the latest action")
    @MainActor
    func composeAcceleratorRespectsDisabledAndUpdatedActions() throws {
        var invocations = 0
        let fixture = ComposeAcceleratorFixture { invocations += 1 }
        defer { fixture.window.close() }
        fixture.bridge.sendAction = nil
        fixture.bridge.updateToolbar()
        #expect(try fixture.window.performKeyEquivalent(with: fixture.event()))
        #expect(invocations == 0)

        fixture.bridge.sendAction = { invocations += 10 }
        fixture.bridge.updateToolbar()
        #expect(try fixture.window.performKeyEquivalent(with: fixture.event()))
        #expect(invocations == 10)

        fixture.bridge.removeFromSuperview()
        #expect(fixture.delegate.sendAction == nil)
        #expect(try fixture.window.performKeyEquivalent(with: fixture.event()))
        #expect(invocations == 10)
    }

    @Test("the compose bridge hands the window close action to the toolbar delegate and clears it on removal")
    @MainActor
    func composeBridgePublishesWindowCloseAction() {
        var closeRequests = 0
        let fixture = ComposeAcceleratorFixture {}
        defer { fixture.window.close() }
        fixture.bridge.windowCloseAction = { _ in
            closeRequests += 1
            return true
        }
        fixture.bridge.updateToolbar()
        #expect(fixture.delegate.windowCloseAction?(.window) == true)
        #expect(closeRequests == 1)

        fixture.bridge.removeFromSuperview()
        #expect(fixture.delegate.windowCloseAction == nil)
    }

    @Test("compose shortcuts cannot target another window or an auxiliary window without compose toolbar")
    @MainActor
    func composeAcceleratorIsWindowScoped() throws {
        var firstInvocations = 0
        var secondInvocations = 0
        let first = ComposeAcceleratorFixture { firstInvocations += 1 }
        let second = ComposeAcceleratorFixture { secondInvocations += 1 }
        defer { first.window.close(); second.window.close() }

        #expect(try !first.window.performKeyEquivalent(with: second.event()))
        #expect(firstInvocations == 0)
        #expect(secondInvocations == 0)
        #expect(try second.window.performKeyEquivalent(with: second.event()))
        #expect(firstInvocations == 0)
        #expect(secondInvocations == 1)

        first.window.toolbar = nil
        #expect(try !first.window.performKeyEquivalent(with: first.event()))
        #expect(firstInvocations == 0)
    }

    @Test("source contract: native and pointer Send share the live compose guards and undo action")
    func composeAcceleratorUsesSharedSendAction() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BrevMail")
        let compose = try String(contentsOf: sources.appendingPathComponent("ComposeView.swift"), encoding: .utf8)
        let presenter = try String(
            contentsOf: sources.appendingPathComponent("MacMailAuxiliaryWindowPresenter.swift"), encoding: .utf8
        )
        #expect(presenter.contains("let window = MacMailAuxiliaryWindow("))
        #expect(compose.contains("sendAction: isSendButtonDisabled ? nil : performSendButtonAction"))
        #expect(compose.contains("Button(action: performSendButtonAction)"))
        #expect(compose.contains("isInteractionBlocked || (!canSend && pendingUndoSendTask == nil)"))
        #expect(compose.contains("guard !isSendButtonDisabled else { return }"))
        #expect(compose.contains("""
        if pendingUndoSendTask != nil {
                    cancelUndoSend()
                } else {
                    startSend(bypassingSendGuard: false)
        """))
        // Send warnings run before the countdown; the countdown still owns the send.
        #expect(compose.contains("beginCountdown: { beginUndoSend(action: $0) }"))
        #expect(compose.contains("""
        send: { skipsSendGuard in
                        // Tracked so quitting Brev mid-send waits for it (bounded). Run
                        // in place so `isSending` is set in the same main-actor turn the
                        // countdown ends; a close in between would save a draft of it.
                        await ComposeDismissalSaveTracker.shared.perform {
                            await send(bypassingSendGuard: skipsSendGuard)
                        }
        """))
    }

    @Test(
        "auxiliary presentations use standard resizable windows",
        arguments: [
            MailNavigationState.Sheet.compose,
            .themePicker,
            .outbox
        ]
    )
    func auxiliaryPresentationsUseStandardResizableWindows(
        sheet: MailNavigationState.Sheet
    ) {
        let configuration = MacMailAuxiliaryWindowConfiguration.configuration(for: sheet)

        #expect(configuration.styleMask.contains(.titled))
        #expect(configuration.styleMask.contains(.closable))
        #expect(configuration.styleMask.contains(.miniaturizable))
        #expect(configuration.styleMask.contains(.resizable))
        #expect(configuration.defaultSize.width >= configuration.minimumSize.width)
        #expect(configuration.defaultSize.height >= configuration.minimumSize.height)
        #expect(!configuration.title.isEmpty)
        #expect(!configuration.frameAutosaveName.isEmpty)
    }

    @Test("compose windows cannot restore to the cramped legacy popup size")
    func composeWindowsCannotRestoreToCrampedLegacyPopupSize() {
        let configuration = MacMailAuxiliaryWindowConfiguration.configuration(for: .compose)

        #expect(configuration.minimumSize.width >= 680)
        #expect(configuration.minimumSize.height >= 560)
        #expect(configuration.defaultSize.width >= 800)
        #expect(configuration.defaultSize.height >= 660)
    }

    @Test("compose windows use a unified toolbar and message title")
    func composeWindowsUseUnifiedToolbar() {
        let configuration = MacMailAuxiliaryWindowConfiguration.configuration(for: .compose)

        #expect(configuration.styleMask.contains(.fullSizeContentView))
        #expect(configuration.title == ComposePresentation.windowTitle(subject: ""))
        #expect(configuration.titleVisibility == .visible)
        #expect(configuration.titlebarAppearsTransparent)
        #expect(configuration.toolbarStyle == .unified)
        #expect(!configuration.isMovableByWindowBackground)
    }

    @Test("compose toolbar orders Send before format, attachment, and overflow")
    func composeToolbarOrderAndTitleFallback() {
        let configuration = MacMailAuxiliaryWindowConfiguration.configuration(for: .compose)

        #expect(MacComposeToolbarItemIdentifier.defaultOrder == [
            MacComposeToolbarItemIdentifier.send,
            MacComposeToolbarItemIdentifier.scheduleSend,
            .flexibleSpace,
            MacComposeToolbarItemIdentifier.format,
            MacComposeToolbarItemIdentifier.attachment,
            MacComposeToolbarItemIdentifier.more
        ])
        #expect(
            MacComposeToolbarItemIdentifier.itemWidth(for: MacComposeToolbarItemIdentifier.scheduleSend)
                > MacComposeToolbarItemIdentifier.itemWidth(for: MacComposeToolbarItemIdentifier.send)
        )
        #expect(configuration.title == String(localized: "New Message", bundle: .module))
    }

    @Test("detached readers retain a descriptive title with utility chrome")
    @MainActor
    func detachedReadersMatchComposeWindowChrome() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
            styleMask: DetachedMessageWindowChrome.styleMask,
            backing: .buffered,
            defer: false
        )

        window.title = "Project update"
        DetachedMessageWindowChrome.apply(to: window)
        #expect(window.title == "Project update")

        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.titleVisibility == .hidden)
        #expect(window.titlebarAppearsTransparent)
        #expect(window.titlebarSeparatorStyle == .none)
        #expect(window.toolbarStyle == .automatic)
    }

    @Test("first presentation activates the auxiliary window")
    func firstPresentationActivatesAuxiliaryWindow() {
        #expect(MacMailAuxiliaryWindowActivationPolicy.shouldActivate(
            hasWindow: false,
            activeSheet: nil,
            presentedSheet: .compose
        ))
    }

    @Test("switching auxiliary sheets activates the new window")
    func switchingAuxiliarySheetsActivatesNewWindow() {
        #expect(MacMailAuxiliaryWindowActivationPolicy.shouldActivate(
            hasWindow: true,
            activeSheet: .outbox,
            presentedSheet: .compose
        ))
    }

    @Test("refreshing the same auxiliary sheet does not reactivate Brev")
    func refreshingSameAuxiliarySheetDoesNotReactivateBrev() {
        #expect(!MacMailAuxiliaryWindowActivationPolicy.shouldActivate(
            hasWindow: true,
            activeSheet: .compose,
            presentedSheet: .compose
        ))
    }

    @Test("restored auxiliary window frames are clamped onto the visible screen")
    func restoredAuxiliaryWindowFramesAreClampedOntoVisibleScreen() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let restoredFrame = CGRect(x: 242, y: 898, width: 680, height: 592)

        let constrainedFrame = MacMailAuxiliaryWindowPlacementPolicy.constrainedFrame(
            restoredFrame,
            visibleFrame: visibleFrame
        )

        #expect(constrainedFrame.minX >= visibleFrame.minX + 24)
        #expect(constrainedFrame.maxX <= visibleFrame.maxX - 24)
        #expect(constrainedFrame.minY >= visibleFrame.minY + 24)
        #expect(constrainedFrame.maxY <= visibleFrame.maxY - 24)
        #expect(constrainedFrame.size == restoredFrame.size)
    }

    @Test("auxiliary window frames already inside the visible screen stay put")
    func auxiliaryWindowFramesAlreadyInsideVisibleScreenStayPut() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = CGRect(x: 300, y: 150, width: 820, height: 700)

        #expect(MacMailAuxiliaryWindowPlacementPolicy.constrainedFrame(
            frame,
            visibleFrame: visibleFrame
        ) == frame)
    }

    @Test("compose toolbar delegate propagates dark and light theme appearance to hosted toolbar items")
    @MainActor
    func composeToolbarDelegatePropagatesThemeAppearance() throws {
        let fixture = ComposeAcceleratorFixture(action: {})
        let toolbar = try #require(fixture.window.toolbar)
        fixture.delegate.updateContentViews(
            [
                MacComposeToolbarItemIdentifier.scheduleSend: AnyView(
                    ComposeLaterButtonView(
                        isScheduled: false,
                        isEnabled: true,
                        hitTargetSize: 28,
                        usesToolbarStyle: true,
                        action: {}
                    )
                )
            ],
            theme: .brevMonoDark,
            in: toolbar
        )
        let scheduleItem = try #require(
            toolbar.items.first { $0.itemIdentifier == MacComposeToolbarItemIdentifier.scheduleSend }
        )
        let darkHostingView = try #require(scheduleItem.view as? NSHostingView<AnyView>)
        #expect(darkHostingView.appearance?.name == .darkAqua)

        fixture.delegate.updateContentViews(
            [
                MacComposeToolbarItemIdentifier.scheduleSend: AnyView(
                    ComposeLaterButtonView(
                        isScheduled: false,
                        isEnabled: true,
                        hitTargetSize: 28,
                        usesToolbarStyle: true,
                        action: {}
                    )
                )
            ],
            theme: .brevMonoLight,
            in: toolbar
        )
        #expect(darkHostingView.appearance?.name == .aqua)
    }

    @Test("typing replaces only compose toolbar buttons whose content changed")
    @MainActor
    func composeToolbarKeepsUnchangedButtons() throws {
        let fixture = ComposeAcceleratorFixture(action: {})
        defer { fixture.window.close() }
        let toolbar = try #require(fixture.window.toolbar)
        let send = MacComposeToolbarItemIdentifier.send
        let more = MacComposeToolbarItemIdentifier.more
        func update(sendEnabled: Bool, theme: BrevTheme = .brevMonoLight) -> Int {
            let before = fixture.delegate.contentReplacementCount
            fixture.delegate.updateContentViews(
                [send: AnyView(Button("Send") {}.disabled(!sendEnabled)), more: AnyView(Text(verbatim: "More"))],
                revisions: [send: [sendEnabled]], theme: theme, in: toolbar
            )
            return fixture.delegate.contentReplacementCount - before
        }
        #expect(update(sendEnabled: false) == 2)
        // More has no revision, so it always follows the draft.
        #expect(update(sendEnabled: false) == 1)
        #expect(update(sendEnabled: true) == 2)
        #expect(update(sendEnabled: true, theme: .brevMonoDark) == 2)
        #expect(update(sendEnabled: true, theme: .brevMonoDark) == 1)
    }

    @Test("compose toolbar Send item toggles prominent accent style with sendAction on macOS 26+")
    @MainActor
    func composeToolbarSendProminenceTracksSendAction() throws {
        let fixture = ComposeAcceleratorFixture(action: {})
        defer { fixture.window.close() }
        let toolbar = try #require(fixture.window.toolbar)

        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            fixture.delegate.updateContentViews(
                [MacComposeToolbarItemIdentifier.send: AnyView(Button("Send") {})],
                theme: .brevMonoDark,
                in: toolbar
            )
            let sendItem = try #require(
                toolbar.items.first { $0.itemIdentifier == MacComposeToolbarItemIdentifier.send }
            )
            #expect(sendItem.style == .prominent)
            #expect(sendItem.backgroundTintColor != nil)

            for identifier in [
                MacComposeToolbarItemIdentifier.scheduleSend,
                MacComposeToolbarItemIdentifier.format,
                MacComposeToolbarItemIdentifier.attachment,
                MacComposeToolbarItemIdentifier.more
            ] {
                let item = try #require(toolbar.items.first { $0.itemIdentifier == identifier })
                #expect(item.style == .plain)
                #expect(item.backgroundTintColor == nil)
            }

            fixture.delegate.sendAction = nil
            #expect(sendItem.style == .plain)
            #expect(sendItem.backgroundTintColor == nil)
        }
        #endif
    }

    @Test("a new window has its default size and the theme's color behind the title bar")
    @MainActor
    func newWindowUsesDefaultSizeAndThemeColor() throws {
        let configuration = MacMailAuxiliaryWindowConfiguration.configuration(for: .outbox)
        let autosaveKey = "NSWindow Frame \(configuration.frameAutosaveName)Sized"
        UserDefaults.standard.removeObject(forKey: autosaveKey)
        defer { UserDefaults.standard.removeObject(forKey: autosaveKey) }
        let coordinator = MacMailAuxiliaryWindowPresenter
            .Coordinator(sheet: .constant(.outbox)) { _, _ in AnyView(EmptyView()) }
        defer { coordinator.closeWindow(updateBinding: false) }

        func update(_ theme: BrevTheme) {
            coordinator.update(
                sheet: .constant(.outbox),
                makeContent: { _, _ in AnyView(Text(verbatim: "Outbox").frame(minWidth: 380, minHeight: 440)) },
                theme: theme,
                ownerView: NSView()
            )
        }
        update(.brevMonoLight)
        let window = try #require(NSApplication.shared.windows.first { $0.delegate === coordinator })
        #expect(window.contentRect(forFrameRect: window.frame).size == configuration.defaultSize)
        #expect(window.backgroundColor == NSColor(BrevTheme.brevMonoLight.bgPrimary.color))
        update(.brevMonoDark)
        #expect(window.backgroundColor == NSColor(BrevTheme.brevMonoDark.bgPrimary.color))
    }
}

@Suite("MacComposeWindowKeyboard")
@MainActor
struct MacComposeWindowKeyboardTests {
    @MainActor
    private final class Compose {
        var sheet: MailNavigationState.Sheet? = .compose
        var mounted: ComposeView?
    }

    /// Uses the app's own window, close routing and compose view. Command-W comes from the File menu in the app,
    /// so the test brings a menu with that item.
    @Test("Escape dismisses an error, and Command-W then saves the draft and closes the compose window")
    func dismissErrorAndClose() async throws {
        let backend = MockBackend()
        let defaultsName = "MacComposeWindowKeyboardTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defaults.set("plainText", forKey: "compose.messageFormat")
        let compose = Compose()
        let sheet = Binding(get: { compose.sheet }, set: { compose.sheet = $0 })
        let content: (MailNavigationState.Sheet, @escaping () -> Void) -> AnyView = { _, close in
            var view = ComposeView(
                backend: backend,
                from: Correspondent(email: "sender@example.invalid"),
                senderOptions: [],
                prefill: ComposePrefill(to: ["recipient@example.invalid"], subject: "Offer"),
                recoveryDefaults: defaults,
                openDrafts: ComposeOpenDrafts(),
                onClose: close
            )
            view.inspection = { compose.mounted = $0 }
            return AnyView(view.brevPreferenceStore(defaults))
        }
        let coordinator = MacMailAuxiliaryWindowPresenter.Coordinator(sheet: sheet, makeContent: content)
        coordinator.update(sheet: sheet, makeContent: content, theme: .brevMonoLight, ownerView: NSView())
        defer {
            coordinator.closeWindow(updateBinding: false)
            defaults.removePersistentDomain(forName: defaultsName)
        }
        let window = try #require(NSApplication.shared.windows.first { $0.delegate === coordinator })
        await wait(in: window) { Self.editor(in: window.contentView) != nil }
        let editor = try #require(Self.editor(in: window.contentView))
        #expect(window.makeFirstResponder(editor))
        for letter in ["H", "i"] {
            try window.sendEvent(Self.key(letter, code: letter == "H" ? 4 : 34, in: window))
        }
        #expect(editor.string.hasPrefix("Hi"))
        let mounted = try #require(compose.mounted)
        await wait(in: window) { mounted.currentDraft().htmlBody.contains("Hi") }

        await mounted.importAttachments(from: [URL(fileURLWithPath: "/missing/\(UUID().uuidString).pdf")])
        #expect(mounted.currentErrorMessage != nil)
        await settle(window)
        #expect(window.makeFirstResponder(editor))
        try window.sendEvent(Self.key("\u{1B}", code: 53, in: window))
        await wait(in: window) { mounted.currentErrorMessage == nil }
        #expect(mounted.currentErrorMessage == nil)
        #expect(compose.sheet == .compose)
        let id = mounted.currentDraft().id

        let fileMenu = NSMenu()
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w").target = window
        // Typed in the same turn as Command-W, so only closing can save it. On a slow machine the autosave may
        // already have saved the rest.
        #expect(window.makeFirstResponder(editor))
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        try window.sendEvent(Self.key("!", code: 18, in: window))
        #expect(try fileMenu.performKeyEquivalent(with: Self.key("w", code: 13, modifiers: .command, in: window)))
        await wait(in: window) { compose.sheet == nil }

        #expect(compose.sheet == nil)
        #expect(!window.isVisible)
        let draft = try #require(await backend.draft(for: id))
        #expect(draft.htmlBody.contains("Hi!"))
        #expect(draft.subject == "Offer")
    }

    private static func key(
        _ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ))
    }

    private static func editor(in view: NSView?) -> ComposeRichTextView? {
        guard let view else { return nil }
        return view as? ComposeRichTextView ?? view.subviews.lazy.compactMap { editor(in: $0) }.first
    }

    private func wait(in window: NSWindow, until condition: () -> Bool) async {
        for _ in 0 ..< 200 {
            window.layoutIfNeeded()
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    /// Lets SwiftUI put the banner on screen.
    private func settle(_ window: NSWindow) async {
        for _ in 0 ..< 10 {
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(25))
        }
    }
}

@Suite("MacMailAuxiliaryWindowCloseRouting")
struct MacMailAuxiliaryWindowCloseRoutingTests {
    @Test("a window without a content close handler closes at once")
    @MainActor
    func windowWithoutHandlerCloses() {
        #expect(MacMailAuxiliaryWindowCloseRouting.shouldCloseWindow(routingTo: nil))
    }

    @Test("a compose window runs its content close first and closes when the content allows it")
    @MainActor
    func composeWindowRoutesCloseToContent() {
        var reasons: [ComposeMacCloseReason] = []
        #expect(MacMailAuxiliaryWindowCloseRouting.shouldCloseWindow(routingTo: { reason in
            reasons.append(reason)
            return true
        }))
        #expect(reasons == [.window])
    }

    @Test("a compose window stays open when its content refuses to close")
    @MainActor
    func composeWindowStaysOpenWhenContentRefuses() {
        var requests = 0
        #expect(!MacMailAuxiliaryWindowCloseRouting.shouldCloseWindow(routingTo: { _ in
            requests += 1
            return false
        }))
        #expect(requests == 1)
    }

    @Test("closing a compose window asks its delegate once and closes only when it agrees")
    @MainActor
    func composePerformCloseFollowsTheDelegate() {
        final class Delegate: NSObject, NSWindowDelegate {
            var allowsClose = false
            var requests = 0
            var closes = 0
            func windowShouldClose(_: NSWindow) -> Bool {
                requests += 1
                return allowsClose
            }

            func windowWillClose(_: Notification) { closes += 1 }
        }
        let fixture = ComposeAcceleratorFixture {}
        defer { fixture.window.close() }
        let delegate = Delegate()
        fixture.window.delegate = delegate
        fixture.window.performClose(nil)
        #expect(delegate.requests == 1)
        #expect(delegate.closes == 0)
        delegate.allowsClose = true
        fixture.window.performClose(nil)
        #expect(delegate.requests == 2)
        #expect(delegate.closes == 1)
        fixture.window.delegate = nil
    }

    @Test("quit and main-window teardown reach the content as a teardown close")
    @MainActor
    func teardownReasonReachesContent() {
        var reasons: [ComposeMacCloseReason] = []
        _ = MacMailAuxiliaryWindowCloseRouting.shouldCloseWindow(
            routingTo: { reasons.append($0); return true },
            reason: .teardown
        )
        #expect(reasons == [.teardown])
    }
}

@Suite("MacDockedComposeTeardownView")
struct MacDockedComposeTeardownViewTests {
    @MainActor
    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        return window
    }

    @Test("closing the main window runs the docked reply's teardown close once")
    @MainActor
    func mainWindowCloseRunsTeardown() {
        let window = makeWindow()
        let probe = MacDockedComposeTeardownView()
        var runs = 0
        probe.teardownAction = { runs += 1; return true }
        window.contentView?.addSubview(probe)
        window.close()
        #expect(runs == 1)
        // SwiftUI can hand the action back before it removes the closed reply.
        probe.teardownAction = { runs += 1; return true }
        MacDockedComposeTeardownView.runAllTeardowns()
        #expect(runs == 1)
        probe.teardownAction = nil
    }

    @Test("quitting runs every docked reply's teardown close")
    @MainActor
    func quitRunsTeardown() {
        let probe = MacDockedComposeTeardownView()
        var runs = 0
        probe.teardownAction = { runs += 1; return true }
        MacDockedComposeTeardownView.runAllTeardowns()
        #expect(runs == 1)
    }

    @Test("a docked reply that refuses to close is asked again on the next teardown")
    @MainActor
    func refusedTeardownStaysArmed() {
        let probe = MacDockedComposeTeardownView()
        var runs = 0
        probe.teardownAction = { runs += 1; return false }
        MacDockedComposeTeardownView.runAllTeardowns()
        MacDockedComposeTeardownView.runAllTeardowns()
        #expect(runs == 2)
        probe.teardownAction = nil
    }

    @Test("another window closing does not touch the docked reply")
    @MainActor
    func otherWindowCloseIsIgnored() {
        let main = makeWindow()
        let other = makeWindow()
        defer { main.close() }
        let probe = MacDockedComposeTeardownView()
        var runs = 0
        probe.teardownAction = { runs += 1; return true }
        main.contentView?.addSubview(probe)
        other.close()
        #expect(runs == 0)
        probe.teardownAction = nil
    }
}

@MainActor
private final class ComposeAcceleratorFixture {
    let window: MacMailAuxiliaryWindow
    let host = NSHostingController(rootView: Color.clear)
    let delegate = MacComposeToolbarDelegate()
    let bridge: ComposeNativeToolbarContentView

    init(action: @escaping () -> Void) {
        window = MacMailAuxiliaryWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 700),
            styleMask: MacMailAuxiliaryWindowConfiguration.configuration(for: .compose).styleMask,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        let toolbar = NSToolbar(identifier: "ComposeAcceleratorTest")
        toolbar.delegate = delegate
        window.toolbar = toolbar
        bridge = ComposeNativeToolbarContentView(items: [
            MacComposeToolbarItemIdentifier.send: AnyView(Button("Send", action: action))
        ], sendAction: action)
        host.view.addSubview(bridge)
    }

    func event(
        modifiers: NSEvent.ModifierFlags = .command,
        keyCode: UInt16 = 36,
        type: NSEvent.EventType = .keyDown,
        isRepeat: Bool = false,
        timestamp: TimeInterval = 1
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: timestamp,
            windowNumber: window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: isRepeat, keyCode: keyCode
        ))
    }
}
#endif
