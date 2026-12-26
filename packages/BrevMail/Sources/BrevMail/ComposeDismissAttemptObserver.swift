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

/// Rechecks pending editor changes at swipe time and reports a refused dismissal.
///
/// SwiftUI blocks the swipe but has no callback for it. UIKit does:
/// `presentationControllerDidAttemptToDismiss`. SwiftUI owns the sheet's
/// presentation-controller delegate, so this installs a forwarding proxy in
/// front of it: every delegate message still reaches SwiftUI's delegate, and
/// the attempt callback is added on top.
struct ComposeDismissAttemptObserver: UIViewControllerRepresentable {
    let shouldDismiss: () -> Bool
    let onAttempt: () -> Void
    var onPresentationDidSettle: (() -> Void)?

    func makeUIViewController(context: Context) -> ObserverController {
        let controller = ObserverController()
        controller.shouldDismiss = shouldDismiss
        controller.onAttempt = onAttempt
        controller.onPresentationDidSettle = onPresentationDidSettle
        return controller
    }

    func updateUIViewController(_ controller: ObserverController, context: Context) {
        controller.shouldDismiss = shouldDismiss
        controller.onAttempt = onAttempt
        controller.onPresentationDidSettle = onPresentationDidSettle
        // SwiftUI may reinstall its own delegate when the sheet's dismissal
        // flag changes; put the proxy back in front of it.
        DispatchQueue.main.async { [weak controller] in
            controller?.installProxyIfNeeded()
        }
    }

    final class ObserverController: UIViewController {
        var shouldDismiss: (() -> Bool)?
        var onAttempt: (() -> Void)?
        var onPresentationDidSettle: (() -> Void)?
        private var proxy: DelegateProxy?
        private var hasAppeared = false
        private var hasNotifiedPresentationSettled = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.isHidden = true
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            hasAppeared = true
            installProxyIfNeeded()
            schedulePresentationSettledCheck()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            hasAppeared = false
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            DispatchQueue.main.async { [weak self] in
                self?.installProxyIfNeeded()
            }
        }

        private var activeTransitionCoordinator: (any UIViewControllerTransitionCoordinator)? {
            var current: UIViewController? = self
            var root: UIViewController = self
            while let controller = current {
                if let coordinator = controller.transitionCoordinator {
                    return coordinator
                }
                root = controller
                current = controller.parent
            }
            if let coordinator = root.navigationController?.transitionCoordinator {
                return coordinator
            }
            return root.presentingViewController?.transitionCoordinator
        }

        private func schedulePresentationSettledCheck() {
            guard hasAppeared, !hasNotifiedPresentationSettled else { return }
            if let coordinator = activeTransitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { [weak self] context in
                    guard !context.isCancelled else { return }
                    self?.schedulePresentationSettledCheck()
                }
                return
            }
            // Hop one main-queue turn past `viewDidAppear` so UIKit's final
            // presentation CATransaction and SwiftUI's AsyncRenderer display-link
            // frame commit before keyboard input views lay out.
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      hasAppeared,
                      !hasNotifiedPresentationSettled,
                      view.window != nil else { return }
                if activeTransitionCoordinator != nil {
                    schedulePresentationSettledCheck()
                    return
                }
                hasNotifiedPresentationSettled = true
                onPresentationDidSettle?()
            }
        }

        func installProxyIfNeeded() {
            // The presented sheet is the root of this controller's parent chain.
            // Asking a child controller for `presentationController` would
            // fabricate an unrelated one, so go to the root first.
            var root: UIViewController = self
            while let parent = root.parent {
                root = parent
            }
            guard root.presentingViewController != nil,
                  let presentation = root.presentationController else { return }
            if let proxy, presentation.delegate === proxy { return }
            let proxy = DelegateProxy(
                original: presentation.delegate,
                shouldDismiss: { [weak self] in self?.shouldDismiss?() ?? true },
                onAttempt: { [weak self] in self?.onAttempt?() }
            )
            self.proxy = proxy
            presentation.delegate = proxy
        }
    }

    /// Forwards everything to the delegate SwiftUI installed and adds the
    /// "attempted to dismiss" callback.
    final class DelegateProxy: NSObject, UIAdaptivePresentationControllerDelegate {
        private weak var original: UIAdaptivePresentationControllerDelegate?
        private let shouldDismiss: () -> Bool
        private let onAttempt: () -> Void

        init(
            original: UIAdaptivePresentationControllerDelegate?,
            shouldDismiss: @escaping () -> Bool,
            onAttempt: @escaping () -> Void
        ) {
            self.original = original
            self.shouldDismiss = shouldDismiss
            self.onAttempt = onAttempt
        }

        func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
            guard original?.presentationControllerShouldDismiss?(presentationController) ?? true else { return false }
            return shouldDismiss()
        }

        func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
            onAttempt()
            original?.presentationControllerDidAttemptToDismiss?(presentationController)
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (original as AnyObject?)?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            if let original, (original as AnyObject).responds(to: selector) {
                return original
            }
            return super.forwardingTarget(for: selector)
        }
    }
}
#endif
