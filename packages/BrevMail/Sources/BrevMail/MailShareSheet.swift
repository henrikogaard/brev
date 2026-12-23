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
    fileprivate static func resolvePresenter(from anchorController: UIViewController) -> UIViewController? {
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
    let item: PendingAttachmentShare?
    /// Gets the place of the saved copy, or `nil` when nothing was saved.
    let onFinish: @MainActor (URL?) -> Void

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        fileprivate var onFinish: @MainActor (URL?) -> Void
        fileprivate var shown: (itemID: UUID, picker: UIDocumentPickerViewController)?

        fileprivate init(onFinish: @escaping @MainActor (URL?) -> Void) {
            self.onFinish = onFinish
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(at: urls.first, ifShowing: controller)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish(at: nil, ifShowing: controller)
        }

        /// The user swiped the picker away.
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            finish(at: nil, ifShowing: presentationController.presentedViewController)
        }

        private func finish(at place: URL?, ifShowing controller: UIViewController) {
            guard let shown, shown.picker === controller else { return }
            self.shown = nil
            onFinish(place)
        }

        /// Closes a picker that the reader no longer waits for.
        fileprivate func close() {
            shown?.picker.presentingViewController?.dismiss(animated: true)
            shown = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context _: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ anchorController: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.onFinish = onFinish
        guard coordinator.shown?.itemID != item?.id else { return }
        coordinator.close()
        guard let item, let presenter = IOSAttachmentSharePresenter.resolvePresenter(from: anchorController)
        else { return }

        let picker = UIDocumentPickerViewController(forExporting: [item.fileURL], asCopy: true)
        picker.delegate = coordinator
        picker.presentationController?.delegate = coordinator
        coordinator.shown = (item.id, picker)
        // A sheet or menu that is just closing must be gone first.
        if let closing = presenter.presentedViewController?.transitionCoordinator {
            closing.animate(alongsideTransition: nil) { _ in
                if coordinator.shown?.picker === picker { presenter.present(picker, animated: true) }
            }
        } else {
            presenter.present(picker, animated: true)
        }
    }

    static func dismantleUIViewController(_: UIViewController, coordinator: Coordinator) {
        guard coordinator.shown != nil else { return }
        coordinator.close()
        Task { @MainActor in coordinator.onFinish(nil) }
    }
}
#endif
