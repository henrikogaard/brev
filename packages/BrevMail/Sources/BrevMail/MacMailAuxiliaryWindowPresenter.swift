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
import BrevThemes
import SwiftUI

struct MacMailAuxiliaryWindowConfiguration: Equatable {
    let title: String
    let defaultSize: CGSize
    let minimumSize: CGSize
    let frameAutosaveName: String
    let styleMask: NSWindow.StyleMask
    let titleVisibility: NSWindow.TitleVisibility
    let titlebarAppearsTransparent: Bool
    let toolbarStyle: NSWindow.ToolbarStyle
    let isMovableByWindowBackground: Bool

    static func configuration(for sheet: MailNavigationState.Sheet) -> Self {
        switch sheet {
        case .compose:
            return Self(
                title: String(localized: "New Message", bundle: .module),
                defaultSize: CGSize(width: 820, height: 700),
                minimumSize: CGSize(width: 680, height: 560),
                frameAutosaveName: "BrevComposeWindow",
                styleMask: composeStyleMask,
                titleVisibility: .visible,
                titlebarAppearsTransparent: true,
                toolbarStyle: .unified,
                isMovableByWindowBackground: false
            )
        case .themePicker:
            return Self(
                title: String(localized: "Theme", bundle: .module),
                defaultSize: CGSize(width: 400, height: 520),
                minimumSize: CGSize(width: 340, height: 420),
                frameAutosaveName: "BrevThemeWindow",
                styleMask: standardStyleMask,
                titleVisibility: .visible,
                titlebarAppearsTransparent: false,
                toolbarStyle: .automatic,
                isMovableByWindowBackground: false
            )
        case .createTask:
            return Self(
                title: String(localized: "Create Task", bundle: .module),
                defaultSize: CGSize(width: 460, height: 520),
                minimumSize: CGSize(width: 380, height: 440),
                frameAutosaveName: "BrevCreateTaskWindow",
                styleMask: standardStyleMask,
                titleVisibility: .hidden,
                titlebarAppearsTransparent: true,
                toolbarStyle: .unifiedCompact,
                isMovableByWindowBackground: true
            )
        case .createRule:
            return Self(
                title: String(localized: "Create Rule", bundle: .module),
                defaultSize: CGSize(width: 460, height: 560),
                minimumSize: CGSize(width: 380, height: 460),
                frameAutosaveName: "BrevCreateRuleWindow",
                styleMask: standardStyleMask,
                titleVisibility: .hidden,
                titlebarAppearsTransparent: true,
                toolbarStyle: .unifiedCompact,
                isMovableByWindowBackground: true
            )
        case .createMeeting:
            return Self(
                title: String(localized: "Create Meeting", bundle: .module),
                defaultSize: CGSize(width: 460, height: 600),
                minimumSize: CGSize(width: 380, height: 480),
                frameAutosaveName: "BrevCreateMeetingWindow",
                styleMask: standardStyleMask,
                titleVisibility: .hidden,
                titlebarAppearsTransparent: true,
                toolbarStyle: .unifiedCompact,
                isMovableByWindowBackground: true
            )
        case .messageNote:
            return Self(
                title: String(localized: "Message Note", bundle: .module),
                defaultSize: CGSize(width: 460, height: 420),
                minimumSize: CGSize(width: 380, height: 340),
                frameAutosaveName: "BrevMessageNoteWindow",
                styleMask: standardStyleMask,
                titleVisibility: .hidden,
                titlebarAppearsTransparent: true,
                toolbarStyle: .unifiedCompact,
                isMovableByWindowBackground: true
            )
        case .followUp:
            return Self(
                title: String(localized: "Follow Up", bundle: .module),
                defaultSize: CGSize(width: 460, height: 520),
                minimumSize: CGSize(width: 380, height: 420),
                frameAutosaveName: "BrevFollowUpWindow",
                styleMask: standardStyleMask,
                titleVisibility: .hidden,
                titlebarAppearsTransparent: true,
                toolbarStyle: .unifiedCompact,
                isMovableByWindowBackground: true
            )
        case .moveTo:
            return Self(
                title: String(localized: "Move To", bundle: .module),
                defaultSize: CGSize(width: 380, height: 440),
                minimumSize: CGSize(width: 320, height: 360),
                frameAutosaveName: "BrevMoveToWindow",
                styleMask: standardStyleMask,
                titleVisibility: .hidden,
                titlebarAppearsTransparent: true,
                toolbarStyle: .unifiedCompact,
                isMovableByWindowBackground: true
            )
        case .copyTo:
            return Self(
                title: String(localized: "Copy To", bundle: .module),
                defaultSize: CGSize(width: 380, height: 440),
                minimumSize: CGSize(width: 320, height: 360),
                frameAutosaveName: "BrevCopyToWindow",
                styleMask: standardStyleMask,
                titleVisibility: .hidden,
                titlebarAppearsTransparent: true,
                toolbarStyle: .unifiedCompact,
                isMovableByWindowBackground: true
            )
        case .copyToLocal, .moveToLocal:
            return Self(
                title: String(localized: "Local Folder", bundle: .module),
                defaultSize: CGSize(width: 380, height: 440),
                minimumSize: CGSize(width: 320, height: 360),
                frameAutosaveName: "BrevLocalFolderWindow",
                styleMask: standardStyleMask,
                titleVisibility: .hidden,
                titlebarAppearsTransparent: true,
                toolbarStyle: .unifiedCompact,
                isMovableByWindowBackground: true
            )
        case .messageProperties, .viewSource, .showHeaders:
            return Self(
                title: String(localized: "Message Details", bundle: .module),
                defaultSize: CGSize(width: 600, height: 540),
                minimumSize: CGSize(width: 440, height: 360),
                frameAutosaveName: "BrevMessageDetailsWindow",
                styleMask: standardStyleMask,
                titleVisibility: .hidden,
                titlebarAppearsTransparent: true,
                toolbarStyle: .unifiedCompact,
                isMovableByWindowBackground: true
            )
        case .outbox:
            return Self(
                title: String(localized: "Outbox", bundle: .module),
                defaultSize: CGSize(width: 420, height: 480),
                minimumSize: CGSize(width: 340, height: 360),
                frameAutosaveName: "BrevOutboxWindow",
                styleMask: standardStyleMask,
                titleVisibility: .visible,
                titlebarAppearsTransparent: false,
                toolbarStyle: .automatic,
                isMovableByWindowBackground: false
            )
        case .keyboardShortcuts:
            // Presented as a sheet only on iPadOS (#79); macOS uses the
            // dedicated Keyboard Shortcuts window scene. This config exists
            // for exhaustiveness.
            return Self(
                title: String(localized: "keyboardShortcuts.action", bundle: .module),
                defaultSize: CGSize(width: 440, height: 520),
                minimumSize: CGSize(width: 380, height: 400),
                frameAutosaveName: "BrevKeyboardShortcutsWindow",
                styleMask: standardStyleMask,
                titleVisibility: .visible,
                titlebarAppearsTransparent: false,
                toolbarStyle: .automatic,
                isMovableByWindowBackground: false
            )
        }
    }

    private static let standardStyleMask: NSWindow.StyleMask = [
        .titled,
        .closable,
        .miniaturizable,
        .resizable
    ]

    private static let composeStyleMask: NSWindow.StyleMask = [
        .titled,
        .closable,
        .miniaturizable,
        .resizable,
        .fullSizeContentView
    ]
}

enum MacComposeToolbarItemIdentifier {
    static let send = NSToolbarItem.Identifier("BrevComposeSend")
    static let scheduleSend = NSToolbarItem.Identifier("BrevComposeScheduleSend")
    static let format = NSToolbarItem.Identifier("BrevComposeFormat")
    static let attachment = NSToolbarItem.Identifier("BrevComposeAttachment")
    static let more = NSToolbarItem.Identifier("BrevComposeMore")

    static let defaultOrder: [NSToolbarItem.Identifier] = [
        send,
        scheduleSend,
        .flexibleSpace,
        format,
        attachment,
        more
    ]

    static func itemWidth(for identifier: NSToolbarItem.Identifier) -> CGFloat {
        if identifier == attachment || identifier == send { return 84 }
        return identifier == scheduleSend || identifier == format ? 92 : 42
    }
}

@MainActor
final class MacComposeToolbarDelegate: NSObject, NSToolbarDelegate {
    /// What a toolbar item last showed, so an unchanged one is left alone while the user types.
    private struct Applied: Equatable {
        let item: ObjectIdentifier
        let revision: AnyHashable
        let theme: BrevTheme
    }

    private struct AppliedStyle: Equatable {
        let item: ObjectIdentifier
        /// The tint's theme for the filled Send button, `nil` for a plain item.
        let prominentTheme: BrevTheme?
    }

    private var contentViews: [NSToolbarItem.Identifier: AnyView] = [:]
    private var revisions: [NSToolbarItem.Identifier: AnyHashable] = [:]
    private var applied: [NSToolbarItem.Identifier: Applied] = [:]
    private var appliedStyles: [NSToolbarItem.Identifier: AppliedStyle] = [:]
    /// Counts hosted buttons replaced by `updateContentViews` (testing hook).
    private(set) var contentReplacementCount = 0
    private var theme: BrevTheme = .brevMonoLight
    private weak var observedToolbar: NSToolbar?
    var sendAction: (() -> Void)? {
        didSet {
            updateSendToolbarItemProminence(in: observedToolbar)
        }
    }

    /// The compose's own close, run when the window is asked to close so
    /// unsaved work is saved the same way as the compose's Close button.
    /// Returns `false` when the compose refuses to close right now.
    var windowCloseAction: ((ComposeMacCloseReason) -> Bool)?

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        MacComposeToolbarItemIdentifier.defaultOrder
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        MacComposeToolbarItemIdentifier.defaultOrder
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        observedToolbar = toolbar
        guard let action = action(for: itemIdentifier) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = action.accessibilityLabel
        item.paletteLabel = action.accessibilityLabel
        let width = MacComposeToolbarItemIdentifier.itemWidth(for: itemIdentifier)
        let size = NSSize(width: width, height: 36)
        let content = contentViews[itemIdentifier] ?? AnyView(EmptyView())
        let hostingView = NSHostingView(rootView: themedRootView(content, width: width))
        hostingView.appearance = NSAppearance(named: theme.mode == .dark ? .darkAqua : .aqua)
        hostingView.frame = NSRect(origin: .zero, size: size)
        item.view = hostingView
        item.minSize = size
        item.maxSize = size
        applyToolbarItemStyle(item)
        applied[itemIdentifier] = appliedContent(for: item)
        return item
    }

    private func appliedContent(for item: NSToolbarItem) -> Applied? {
        revisions[item.itemIdentifier].map { Applied(item: ObjectIdentifier(item), revision: $0, theme: theme) }
    }

    /// Shows the newest buttons.
    /// - Parameter revisions: A value per button that changes with everything it shows. A button whose
    ///   value and theme are unchanged keeps its view; one without a value is always replaced.
    func updateContentViews(
        _ views: [NSToolbarItem.Identifier: AnyView],
        revisions: [NSToolbarItem.Identifier: AnyHashable] = [:],
        theme: BrevTheme? = nil,
        in toolbar: NSToolbar?
    ) {
        observedToolbar = toolbar ?? observedToolbar
        contentViews = views
        self.revisions = revisions
        if let theme {
            self.theme = theme
        }
        let appearance = NSAppearance(named: self.theme.mode == .dark ? .darkAqua : .aqua)
        for item in toolbar?.items ?? [] {
            applyToolbarItemStyle(item)
            guard let content = views[item.itemIdentifier],
                  let hostingView = item.view as? NSHostingView<AnyView> else {
                continue
            }
            let next = appliedContent(for: item)
            if let next, applied[item.itemIdentifier] == next { continue }
            applied[item.itemIdentifier] = next
            contentReplacementCount += 1
            let width = MacComposeToolbarItemIdentifier.itemWidth(for: item.itemIdentifier)
            hostingView.rootView = themedRootView(content, width: width)
            hostingView.appearance = appearance
            hostingView.frame = NSRect(x: 0, y: 0, width: width, height: 36)
        }
    }

    private func updateSendToolbarItemProminence(in toolbar: NSToolbar?) {
        guard let sendItem = toolbar?.items.first(where: { $0.itemIdentifier == MacComposeToolbarItemIdentifier.send }) else {
            return
        }
        applyToolbarItemStyle(sendItem)
    }

    private func applyToolbarItemStyle(_ item: NSToolbarItem) {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let isProminent = item.itemIdentifier == MacComposeToolbarItemIdentifier.send
                && sendAction != nil
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            let next = AppliedStyle(item: ObjectIdentifier(item), prominentTheme: isProminent ? theme : nil)
            guard appliedStyles[item.itemIdentifier] != next else { return }
            appliedStyles[item.itemIdentifier] = next
            if isProminent {
                item.style = .prominent
                item.backgroundTintColor = NSColor(theme.accent.color)
            } else {
                item.style = .plain
                item.backgroundTintColor = nil
            }
        }
        #endif
    }

    private func themedRootView(_ content: AnyView, width: CGFloat) -> AnyView {
        AnyView(
            content
                .frame(width: width, height: 36)
                .brevSheetAppearance(theme)
                .environment(\.colorScheme, theme.mode.colorScheme)
        )
    }

    private func action(for identifier: NSToolbarItem.Identifier) -> ComposeToolbarAction? {
        switch identifier {
        case MacComposeToolbarItemIdentifier.send:
            .send
        case MacComposeToolbarItemIdentifier.scheduleSend:
            .scheduleSend
        case MacComposeToolbarItemIdentifier.format:
            .format
        case MacComposeToolbarItemIdentifier.attachment:
            .attach
        case MacComposeToolbarItemIdentifier.more:
            .moreActions
        default:
            nil
        }
    }
}

@MainActor
final class MacMailAuxiliaryWindow: NSWindow {
    /// A compose with edits answers "not yet" and closes itself once its draft
    /// is saved. `NSWindow` would beep at that answer as if closing had failed.
    override func performClose(_ sender: Any?) {
        guard attachedSheet == nil, toolbar?.delegate is MacComposeToolbarDelegate, let delegate else {
            super.performClose(sender)
            return
        }
        if delegate.windowShouldClose?(self) ?? true { close() }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.keyCode == 36,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command,
              event.windowNumber == windowNumber,
              let delegate = toolbar?.delegate as? MacComposeToolbarDelegate else {
            return super.performKeyEquivalent(with: event)
        }

        // The toolbar's separate SwiftUI host does not receive the content editor's shortcuts.
        // Consume repeats and disabled actions too, without falling through to a second handler.
        if !event.isARepeat, attachedSheet == nil {
            delegate.sendAction?()
        }
        return true
    }
}

/// Decides whether a window-level close (close button, Command-W,
/// File > Close) closes an auxiliary window at once or goes to its content.
enum MacMailAuxiliaryWindowCloseRouting {
    /// Returns `true` when the window may close now. When the content
    /// registered a close action, that action runs first and its answer
    /// decides; a refusal keeps the window open.
    /// - Parameter reason: Passed on to the content's close action.
    @MainActor
    static func shouldCloseWindow(
        routingTo contentCloseAction: ((ComposeMacCloseReason) -> Bool)?,
        reason: ComposeMacCloseReason = .window
    ) -> Bool {
        guard let contentCloseAction else { return true }
        return contentCloseAction(reason)
    }
}

/// Lets quitting Brev save open compose windows and docked replies first.
public enum MacComposeWindowTermination {
    /// Runs each open compose window's and docked reply's own close, which
    /// saves unsaved text as a draft, then waits up to `timeout` for those
    /// saves. A pending undo-send countdown is cancelled and its message saved
    /// as a draft; a send already under way is left running and waited for
    /// within the same `timeout`.
    @MainActor
    public static func closeComposeWindowsAndWaitForSaves(timeout: Duration) async {
        MacDockedComposeTeardownView.runAllTeardowns()
        for window in NSApp.windows {
            let delegate = window.toolbar?.delegate as? MacComposeToolbarDelegate
            _ = MacMailAuxiliaryWindowCloseRouting.shouldCloseWindow(
                routingTo: delegate?.windowCloseAction,
                reason: .teardown
            )
        }
        _ = await ComposeDismissalSaveTracker.shared.waitForPendingSaves(timeout: timeout)
    }
}

enum MacMailAuxiliaryWindowActivationPolicy {
    static func shouldActivate(
        hasWindow: Bool,
        activeSheet: MailNavigationState.Sheet?,
        presentedSheet: MailNavigationState.Sheet
    ) -> Bool {
        !hasWindow || activeSheet != presentedSheet
    }
}

enum MacMailAuxiliaryWindowPlacementPolicy {
    static func constrainedFrame(
        _ frame: CGRect,
        visibleFrame: CGRect,
        margin: CGFloat = 24
    ) -> CGRect {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else {
            return frame
        }

        let horizontalMargin = min(margin, visibleFrame.width / 2)
        let verticalMargin = min(margin, visibleFrame.height / 2)
        let maxWidth = max(1, visibleFrame.width - horizontalMargin * 2)
        let maxHeight = max(1, visibleFrame.height - verticalMargin * 2)
        let width = min(frame.width, maxWidth)
        let height = min(frame.height, maxHeight)

        let minX = visibleFrame.minX + horizontalMargin
        let maxX = visibleFrame.maxX - horizontalMargin - width
        let minY = visibleFrame.minY + verticalMargin
        let maxY = visibleFrame.maxY - verticalMargin - height

        return CGRect(
            x: clampedOrigin(frame.minX, minimum: minX, maximum: maxX),
            y: clampedOrigin(frame.minY, minimum: minY, maximum: maxY),
            width: width,
            height: height
        )
    }

    private static func clampedOrigin(
        _ value: CGFloat,
        minimum: CGFloat,
        maximum: CGFloat
    ) -> CGFloat {
        if maximum < minimum {
            return minimum
        }
        return min(max(value, minimum), maximum)
    }
}

struct MacMailAuxiliaryWindowPresenter: NSViewRepresentable {
    @Binding var sheet: MailNavigationState.Sheet?
    let makeContent: (MailNavigationState.Sheet, @escaping () -> Void) -> AnyView

    func makeCoordinator() -> Coordinator {
        Coordinator(sheet: $sheet, makeContent: makeContent)
    }

    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.update(
            sheet: $sheet,
            makeContent: makeContent,
            theme: context.environment.brevTheme,
            ownerView: view
        )
    }

    static func dismantleNSView(_: NSView, coordinator: Coordinator) {
        coordinator.dismantle()
    }

    @MainActor
    final class Coordinator: NSObject, NSWindowDelegate {
        private var sheet: Binding<MailNavigationState.Sheet?>
        private var makeContent: (MailNavigationState.Sheet, @escaping () -> Void) -> AnyView
        private var theme: BrevTheme = .brevMonoLight
        private weak var ownerView: NSView?
        private var window: NSWindow?
        private var hostingController: NSHostingController<AnyView>?
        private var activeSheet: MailNavigationState.Sheet?
        private var composeToolbarDelegate: MacComposeToolbarDelegate?
        /// Set once the owning view is gone, so a compose closing itself then
        /// does not write the owner's sheet binding.
        private var isDismantled = false

        init(
            sheet: Binding<MailNavigationState.Sheet?>,
            makeContent: @escaping (MailNavigationState.Sheet, @escaping () -> Void) -> AnyView
        ) {
            self.sheet = sheet
            self.makeContent = makeContent
        }

        func update(
            sheet: Binding<MailNavigationState.Sheet?>,
            makeContent: @escaping (MailNavigationState.Sheet, @escaping () -> Void) -> AnyView,
            theme: BrevTheme,
            ownerView: NSView
        ) {
            self.sheet = sheet
            self.makeContent = makeContent
            self.theme = theme
            self.ownerView = ownerView

            guard let presentedSheet = sheet.wrappedValue else {
                closeWindow(updateBinding: false)
                return
            }

            present(presentedSheet)
        }

        func closeWindow(updateBinding: Bool) {
            composeToolbarDelegate?.sendAction = nil
            composeToolbarDelegate?.windowCloseAction = nil
            if updateBinding {
                sheet.wrappedValue = nil
            }

            guard let window else {
                hostingController = nil
                activeSheet = nil
                return
            }

            window.delegate = nil
            window.close()
            self.window = nil
            hostingController = nil
            activeSheet = nil
        }

        /// The owning view (the main window's content) is going away. A
        /// compose window first runs its own close, so unsaved text is saved
        /// as a draft; the window closes either way.
        func dismantle() {
            isDismantled = true
            _ = MacMailAuxiliaryWindowCloseRouting.shouldCloseWindow(
                routingTo: composeToolbarDelegate?.windowCloseAction,
                reason: .teardown
            )
            closeWindow(updateBinding: false)
        }

        /// A compose window asks the compose to close itself. A dirty draft is
        /// saved first: the window stays open meanwhile, and closes through
        /// `onClose` only when that save succeeds.
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard sender === window else { return true }
            // When the compose agrees, it has already closed this window through
            // `onClose` → `closeWindow`, which clears the delegate. Returning
            // `true` then lets `performClose:` call `close()` a second time on
            // the closed window; that is a harmless no-op.
            return MacMailAuxiliaryWindowCloseRouting.shouldCloseWindow(
                routingTo: composeToolbarDelegate?.windowCloseAction
            )
        }

        func windowWillClose(_ notification: Notification) {
            guard notification.object as? NSWindow === window else { return }
            composeToolbarDelegate?.sendAction = nil
            composeToolbarDelegate?.windowCloseAction = nil
            sheet.wrappedValue = nil
            window?.delegate = nil
            window = nil
            hostingController = nil
            activeSheet = nil
        }

        private func present(_ presentedSheet: MailNavigationState.Sheet) {
            let close: () -> Void = { [weak self] in
                guard let self else { return }
                if !isDismantled {
                    sheet.wrappedValue = nil
                }
                closeWindow(updateBinding: false)
            }
            let rootView = makeContent(presentedSheet, close)
            let shouldActivate = MacMailAuxiliaryWindowActivationPolicy.shouldActivate(
                hasWindow: window != nil,
                activeSheet: activeSheet,
                presentedSheet: presentedSheet
            )

            if window == nil || activeSheet != presentedSheet {
                closeWindow(updateBinding: false)
                createWindow(for: presentedSheet, rootView: rootView)
            } else {
                hostingController?.rootView = rootView
            }
            // The transparent title bar shows the window's own color above the content.
            window?.backgroundColor = NSColor(theme.bgPrimary.color)

            if shouldActivate {
                window?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }

        private func createWindow(
            for sheet: MailNavigationState.Sheet,
            rootView: AnyView
        ) {
            let configuration = MacMailAuxiliaryWindowConfiguration.configuration(for: sheet)
            let hostingController = NSHostingController(rootView: rootView)
            let window = MacMailAuxiliaryWindow(
                contentRect: NSRect(origin: .zero, size: configuration.defaultSize),
                styleMask: configuration.styleMask,
                backing: .buffered,
                defer: false
            )

            window.title = configuration.title
            window.minSize = configuration.minimumSize
            window.contentMinSize = configuration.minimumSize
            window.titleVisibility = configuration.titleVisibility
            window.titlebarAppearsTransparent = configuration.titlebarAppearsTransparent
            window.toolbarStyle = configuration.toolbarStyle
            if sheet == .compose {
                let toolbarDelegate = MacComposeToolbarDelegate()
                let toolbar = NSToolbar(identifier: "BrevComposeToolbar")
                toolbar.delegate = toolbarDelegate
                toolbar.displayMode = .iconOnly
                window.toolbar = toolbar
                composeToolbarDelegate = toolbarDelegate
            } else {
                composeToolbarDelegate = nil
            }
            window.isMovableByWindowBackground = configuration.isMovableByWindowBackground
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.delegate = self
            window.contentViewController = hostingController
            // The content controller has just shrunk the window to the smallest size its content fits in.
            window.setContentSize(configuration.defaultSize)
            window.center()
            // "Sized" leaves behind the too small frames that earlier versions saved.
            _ = window.setFrameAutosaveName(configuration.frameAutosaveName + "Sized")

            if let parentFrame = ownerView?.window?.frame, window.frame.origin == .zero {
                window.setFrameOrigin(
                    CGPoint(
                        x: parentFrame.midX - configuration.defaultSize.width / 2,
                        y: parentFrame.midY - configuration.defaultSize.height / 2
                    )
                )
            }

            constrainToVisibleScreen(window)

            self.window = window
            self.hostingController = hostingController
            activeSheet = sheet
        }

        private func constrainToVisibleScreen(_ window: NSWindow) {
            guard let visibleFrame = (
                window.screen
                    ?? ownerView?.window?.screen
                    ?? NSScreen.main
            )?.visibleFrame else {
                return
            }

            let constrainedFrame = MacMailAuxiliaryWindowPlacementPolicy.constrainedFrame(
                window.frame,
                visibleFrame: visibleFrame
            )
            if constrainedFrame != window.frame {
                window.setFrame(constrainedFrame, display: false)
            }
        }
    }
}
#endif
