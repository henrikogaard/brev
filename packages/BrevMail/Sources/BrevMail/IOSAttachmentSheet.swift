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

/// The system's sheet to save or share a downloaded attachment. A window shows one at a time. It belongs to no view,
/// because the reader may scroll the attachment away or show another message while the user chooses.
@MainActor
final class IOSAttachmentSheet: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    enum Purpose { case save, share }

    /// The one that UIKit was asked for and that is not on screen yet. A second request in that moment would be lost.
    private weak static var opening: IOSAttachmentSheet?

    private let purpose: Purpose
    private weak var sheet: UIViewController?
    private var isAnswered = false
    private var place: URL?

    private init(_ purpose: Purpose) { self.purpose = purpose }

    /// Returns when the user is done with the sheet, with the place where a copy of `file` was saved. The sheet waits while
    /// another one or a menu moves in the window of `attachments`, and never opens when nobody wants it anymore. Once open,
    /// it stays until the user answers.
    static func open(
        _ purpose: Purpose,
        file: URL,
        over attachments: MessageAttachmentController,
        isWanted: @MainActor () -> Bool,
        onOpen: @MainActor () -> Void
    ) async -> URL? {
        let question = IOSAttachmentSheet(purpose)
        while !Task.isCancelled, isWanted(), attachments.window != nil {
            if opening == nil, question.present(file, over: attachments),
               await question.waitForAnswer(over: attachments, onOpen: onOpen) {
                return question.place
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    /// The controller on top, or `nil` while a sheet or menu opens or closes, because UIKit then ignores another one.
    private static func topAtRest(in window: UIWindow?) -> UIViewController? {
        var top = window?.rootViewController
        while let next = top?.presentedViewController {
            guard !next.isBeingPresented, !next.isBeingDismissed,
                  !(next is UIDocumentPickerViewController), !(next is UIActivityViewController) else { return nil }
            top = next
        }
        return top
    }

    private func present(_ file: URL, over attachments: MessageAttachmentController) -> Bool {
        guard let top = Self.topAtRest(in: attachments.window) else { return false }
        let sheet: UIViewController
        switch purpose {
        case .save:
            sheet = savePicker(for: file)
        case .share:
            let isInView = attachments.anchor?.isDescendant(of: top.view) == true
            sheet = shareSheet(for: file, pointingAt: isInView ? attachments.anchor : top.view)
        }
        self.sheet = sheet
        Self.opening = self
        top.present(sheet, animated: true)
        return true
    }

    private func savePicker(for file: URL) -> UIViewController {
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        picker.delegate = self
        return picker
    }

    private func shareSheet(for file: URL, pointingAt view: UIView?) -> UIViewController {
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.completionWithItemsHandler = { [weak self] activity, isCompleted, _, _ in
            // Backing out of an app or action leads back to the sheet, which still needs the file.
            guard isCompleted || activity == nil else { return }
            Task { @MainActor in self?.isAnswered = true }
        }
        // An iPad shows it as a popover and needs to know where.
        if let view, let popover = sheet.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = IOSPopoverAnchorPolicy.sourceRect(for: view.bounds)
            popover.permittedArrowDirections = [.any]
        }
        return sheet
    }

    /// Returns `false` when the sheet never opened. UIKit opens it after a moment, and drops it silently when another
    /// one comes first. A sheet that stays off the screen for a minute counts as gone. A share sheet that was open gets an
    /// hour, because the app or action that the user chose may still need the file.
    private func waitForAnswer(
        over attachments: MessageAttachmentController, onOpen: @MainActor () -> Void
    ) async -> Bool {
        defer { if Self.opening === self { Self.opening = nil } }
        var wasOpen = false
        var (checksOffScreen, limit) = (0, 600)
        while !isAnswered, sheet != nil, attachments.window != nil, checksOffScreen < limit, !Task.isCancelled {
            if sheet?.presentingViewController == nil {
                checksOffScreen += 1
            } else if !wasOpen {
                wasOpen = true
                Self.opening = nil
                switch purpose {
                case .save: sheet?.presentationController?.delegate = self
                case .share: limit = 36000
                }
                onOpen()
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
        guard closed === sheet, !isAnswered else { return }
        isAnswered = true
        self.place = place
    }
}

/// Tells the attachment controller where its attachments are on screen.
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
            guard let window else { return }
            controller?.window = window
            controller?.anchor = self
        }
    }
}
#endif
