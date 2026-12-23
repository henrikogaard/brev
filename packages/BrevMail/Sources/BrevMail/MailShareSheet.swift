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

#if canImport(UIKit)
import Combine
import SwiftUI
import UIKit

/// Thin wrapper that presents a `UIActivityViewController` from SwiftUI with iPad-safe popover anchoring.
struct MailShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]
    var onComplete: (@MainActor @Sendable () -> Void)?

    func makeUIViewController(context _: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = controller.view
            popover.sourceRect = IOSPopoverAnchorPolicy.sourceRect(for: controller.view.bounds)
            popover.permittedArrowDirections = []
        }
        let completion = onComplete
        controller.completionWithItemsHandler = { _, _, _, _ in
            guard let completion else { return }
            Task { @MainActor in
                completion()
            }
        }
        return controller
    }

    func updateUIViewController(_: UIActivityViewController, context _: Context) {}
}

/// Presents a native `UIActivityViewController` anchored to the SwiftUI view hierarchy so iPad and
/// regular-width foldable presentations always supply a valid `popoverPresentationController` anchor
/// and clean up staged temporary files when dismissed.
struct IOSAttachmentSharePresenter: UIViewControllerRepresentable {
    @Binding var item: PendingAttachmentShare?
    let onDismiss: @MainActor (PendingAttachmentShare) -> Void

    @MainActor
    final class Coordinator {
        var presentedItemID: UUID?
        var pendingItem: PendingAttachmentShare?
        var onDismiss: @MainActor (PendingAttachmentShare) -> Void

        init(onDismiss: @escaping @MainActor (PendingAttachmentShare) -> Void) {
            self.onDismiss = onDismiss
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onDismiss: onDismiss)
    }

    func makeUIViewController(context _: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ anchorController: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.onDismiss = onDismiss
        coordinator.pendingItem = item

        guard let pending = item,
              coordinator.presentedItemID != pending.id
        else {
            return
        }

        guard let presenter = Self.resolvePresenter(from: anchorController) else {
            return
        }

        coordinator.presentedItemID = pending.id
        let activityController = UIActivityViewController(
            activityItems: [pending.fileURL],
            applicationActivities: nil
        )
        if let popover = activityController.popoverPresentationController {
            let anchorView: UIView = anchorController.view.window != nil && !anchorController.view.bounds.isEmpty
                ? anchorController.view
                : presenter.view
            popover.sourceView = anchorView
            popover.sourceRect = IOSPopoverAnchorPolicy.sourceRect(for: anchorView.bounds)
            popover.permittedArrowDirections = [.any]
        }
        activityController.completionWithItemsHandler = { _, _, _, _ in
            Task { @MainActor in
                if coordinator.presentedItemID == pending.id {
                    coordinator.presentedItemID = nil
                }
                if coordinator.pendingItem?.id == pending.id {
                    coordinator.pendingItem = nil
                }
                coordinator.onDismiss(pending)
            }
        }
        presenter.present(activityController, animated: true)
    }

    static func dismantleUIViewController(_: UIViewController, coordinator: Coordinator) {
        if let pending = coordinator.pendingItem, coordinator.presentedItemID == nil {
            coordinator.pendingItem = nil
            coordinator.onDismiss(pending)
        }
    }

    @MainActor
    private static func resolvePresenter(from anchorController: UIViewController) -> UIViewController? {
        var root: UIViewController? = anchorController.view.window != nil
            ? anchorController
            : activeKeyWindowRootViewController()
        while let next = root?.presentedViewController, !next.isBeingDismissed {
            root = next
        }
        return root
    }

    @MainActor
    private static func activeKeyWindowRootViewController() -> UIViewController? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .windows
            .first(where: \.isKeyWindow)?
            .rootViewController
    }
}

/// Asks where to save a downloaded attachment. Unlike SwiftUI's `fileMover`, it also opens when another sheet came up
/// during the download, and it closes when the reader moves on to another message.
struct IOSAttachmentSavePresenter: UIViewControllerRepresentable {
    let controller: MessageAttachmentController

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context _: Context) -> UIViewController {
        let anchor = UIViewController()
        anchor.view.backgroundColor = .clear
        anchor.view.isUserInteractionEnabled = false
        return anchor
    }

    func updateUIViewController(_ anchor: UIViewController, context: Context) {
        context.coordinator.follow(controller, from: anchor)
    }

    static func dismantleUIViewController(_: UIViewController, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        private var controller: MessageAttachmentController?
        private var changes: AnyCancellable?
        private weak var anchor: UIViewController?
        /// The window of the reader, also while a full-screen cover keeps the reader out of it.
        private weak var window: UIWindow?
        /// The file that waits for a place.
        private var waiting: PendingAttachmentShare?
        private var shown: (itemID: UUID, picker: UIDocumentPickerViewController)?
        private var matching: Task<Void, Never>?

        /// Listens to the controller itself, because SwiftUI may not update a reader that is covered.
        fileprivate func follow(_ controller: MessageAttachmentController, from anchor: UIViewController) {
            self.anchor = anchor
            window = anchor.view.window ?? window
            guard self.controller !== controller else { return }
            self.controller = controller
            changes = controller.$pendingSave.sink { [weak self] item in
                MainActor.assumeIsolated { self?.wait(for: item) }
            }
        }

        fileprivate func stop() {
            changes = nil
            let asked = shown == nil ? nil : waiting
            wait(for: nil)
            guard let asked, let controller else { return }
            Task { if controller.pendingSave == asked { controller.finishSave(at: nil) } }
        }

        /// UIKit ignores a sheet that opens or closes while another one is on the move, so this tries until the picker
        /// is open for the waiting file, or gone when no file waits.
        private func wait(for item: PendingAttachmentShare?) {
            waiting = item
            guard matching == nil else { return }
            matching = Task {
                while !matchWaitingFile() {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                matching = nil
            }
        }

        private func matchWaitingFile() -> Bool {
            if let shown, shown.itemID != waiting?.id {
                guard let presenter = shown.picker.presentingViewController else {
                    self.shown = nil
                    return waiting == nil
                }
                if !shown.picker.isBeingDismissed { presenter.dismiss(animated: true) }
                return false
            }
            guard let waiting, shown == nil else { return true }
            guard let presenter = topController() else { return false }
            let picker = UIDocumentPickerViewController(forExporting: [waiting.fileURL], asCopy: true)
            picker.delegate = self
            picker.presentationController?.delegate = self
            presenter.present(picker, animated: true)
            guard picker.presentingViewController != nil else { return false }
            shown = (waiting.id, picker)
            return true
        }

        /// What the user sees on top, or `nil` while a sheet or menu is closing.
        private func topController() -> UIViewController? {
            window = anchor?.view.window ?? window
            var top = anchor?.view.window == nil ? window?.rootViewController : anchor
            while let next = top?.presentedViewController {
                guard !next.isBeingDismissed else { return nil }
                top = next
            }
            return top
        }

        func documentPicker(_ picker: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(at: urls.first, ifShowing: picker)
        }

        func documentPickerWasCancelled(_ picker: UIDocumentPickerViewController) {
            finish(at: nil, ifShowing: picker)
        }

        /// The user swiped the picker away.
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            finish(at: nil, ifShowing: presentationController.presentedViewController)
        }

        private func finish(at place: URL?, ifShowing picker: UIViewController) {
            guard let shown, shown.picker === picker, shown.itemID == waiting?.id else { return }
            self.shown = nil
            controller?.finishSave(at: place)
        }
    }
}
#endif
