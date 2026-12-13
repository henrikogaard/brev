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
import SwiftUI

/// A key typed in the Settings search field that moves through its results.
enum SettingsSearchKey: Equatable {
    case focus
    case up
    case down
    case submit

    /// The key an unmodified key press stands for, if any.
    init?(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) {
        if keyCode == 3, modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            self = .focus
            return
        }
        guard modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return nil }
        switch keyCode {
        case 125: self = .down
        case 126: self = .up
        case 36, 76: self = .submit
        default: return nil
        }
    }
}

/// Routes Find in the Settings window, plus Return and arrow keys while editing its native search field.
struct SettingsSearchKeyMonitor: NSViewRepresentable {
    /// Returns whether it used the key; a key it does not use reaches the field.
    let handle: (SettingsSearchKey) -> Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.start(watching: view)
        return view
    }

    func updateNSView(_: NSView, context: Context) {
        context.coordinator.handle = handle
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(handle: handle)
    }

    static func dismantleNSView(_: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        var handle: (SettingsSearchKey) -> Bool
        private var monitor: Any?

        init(handle: @escaping (SettingsSearchKey) -> Bool) {
            self.handle = handle
        }

        /// Watches key presses in the window that holds `view`. The search
        /// field can sit in a toolbar window of its own, so the field's window
        /// may be a child of the Settings window rather than the same one.
        func start(watching view: NSView) {
            stop()
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak view] event in
                guard let self,
                      let settingsWindow = view?.window,
                      let key = SettingsSearchKey(keyCode: event.keyCode, modifierFlags: event.modifierFlags)
                else { return event }
                if key == .focus {
                    return event.window === settingsWindow && handle(key) ? nil : event
                }
                guard let editor = event.window?.firstResponder as? NSTextView,
                      editor.isFieldEditor,
                      // An input method still composing uses these keys itself.
                      !editor.hasMarkedText(),
                      let field = editor.delegate as? NSSearchField,
                      let fieldWindow = field.window,
                      fieldWindow === settingsWindow || fieldWindow.parent === settingsWindow
                else { return event }
                return handle(key) ? nil : event
            }
        }

        func stop() {
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }

        deinit {
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
        }
    }
}
#endif
