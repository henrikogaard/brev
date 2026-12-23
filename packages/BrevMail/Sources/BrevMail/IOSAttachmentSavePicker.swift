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
import SwiftUI
import UIKit

/// Asks where to save a downloaded attachment. One question is open at a time. It belongs to no view, because the reader
/// may scroll the attachment away or show another message while the user chooses a place.
@MainActor
final class IOSAttachmentSavePicker: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    private static var isAsking = false

    private weak var picker: UIDocumentPickerViewController?
    private var isAnswered = false
    private var place: URL?

    /// Returns where the copy of `file` is, or `nil` when it was not saved. The question waits while a sheet or menu moves
    /// in `window` and goes away when nobody wants it anymore. An open question stays until the user answers.
    static func place(
        for file: URL,
        in window: @MainActor () -> UIWindow?,
        isWanted: @MainActor () -> Bool
    ) async -> URL? {
        let question = IOSAttachmentSavePicker()
        while !Task.isCancelled, isWanted(), window() != nil {
            if !isAsking, question.open(file, in: window()) {
                isAsking = true
                let wasOpen = await question.waitForAnswer(in: window)
                isAsking = false
                if wasOpen { return question.place }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    /// The controller on top, or `nil` while a sheet or menu opens or closes, because UIKit then ignores another one.
    private static func topAtRest(in window: UIWindow?) -> UIViewController? {
        var top = window?.rootViewController
        while let next = top?.presentedViewController {
            guard !next.isBeingPresented, !next.isBeingDismissed, !(next is UIDocumentPickerViewController) else { return nil }
            top = next
        }
        return top
    }

    private func open(_ file: URL, in window: UIWindow?) -> Bool {
        guard let top = Self.topAtRest(in: window) else { return false }
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        picker.delegate = self
        self.picker = picker
        top.present(picker, animated: true)
        return true
    }

    /// Returns `false` when the picker never opened. UIKit opens it after a moment, and drops it silently when another
    /// sheet comes first. A picker that stays off the screen for a minute counts as gone.
    private func waitForAnswer(in window: @MainActor () -> UIWindow?) async -> Bool {
        var wasOpen = false
        var checksOffScreen = 0
        while !isAnswered, picker != nil, window() != nil, checksOffScreen < 600, !Task.isCancelled {
            if picker?.presentingViewController == nil {
                checksOffScreen += 1
            } else if !wasOpen {
                wasOpen = true
                picker?.presentationController?.delegate = self
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return isAnswered || wasOpen
    }

    func documentPicker(_ picker: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        answer(urls.first, in: picker)
    }

    func documentPickerWasCancelled(_ picker: UIDocumentPickerViewController) {
        answer(nil, in: picker)
    }

    /// The user swiped the picker away.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        answer(nil, in: presentationController.presentedViewController)
    }

    private func answer(_ place: URL?, in closed: UIViewController) {
        guard closed === picker, !isAnswered else { return }
        isAnswered = true
        self.place = place
    }
}

/// Tells the attachment controller in which window its attachments are.
struct IOSAttachmentWindowReader: UIViewRepresentable {
    let controller: MessageAttachmentController

    func makeUIView(context _: Context) -> WindowView {
        let view = WindowView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: WindowView, context _: Context) {
        view.controller = controller
        view.reportWindow()
    }

    final class WindowView: UIView {
        weak var controller: MessageAttachmentController?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reportWindow()
        }

        /// Keeps the last window while the attachments are scrolled away or covered.
        func reportWindow() {
            if let window { controller?.window = window }
        }
    }
}
#endif
