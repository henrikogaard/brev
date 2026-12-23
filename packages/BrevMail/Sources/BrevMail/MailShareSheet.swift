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
#endif
