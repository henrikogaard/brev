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
import SnapshotTesting
import Testing

/// Pictures of settings views that load their data in `.task`.
@MainActor
enum LoadedSettingsImage {
    /// A window whose switches keep their colour while another app is in front, as on GitHub.
    private final class ActiveWindow: NSWindow {
        @objc(hasKeyAppearance) private var looksActive: Bool { true }
    }

    // SwiftPM hosts its own NSApplication, without an accessibility client.
    // SwiftUI exposes its nodes only when one is expected.
    private static let enableAccessibility: Void = NSApplication.shared.accessibilitySetValue(
        true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    )

    /// Hosts the view in a window that is never shown and captures it once it shows `text`.
    /// - Parameters:
    ///   - size: The size of the window. A view with a size of its own keeps that one.
    ///   - part: Picks the part of the view to draw.
    static func capture(
        _ controller: NSViewController,
        size: CGSize,
        showing text: String,
        part: (NSView) -> NSRect = \.bounds
    ) async throws -> NSImage {
        try await host(controller, size: size) { view in
            let isLoaded = try await waits(for: text, in: view)
            try #require(isLoaded, "The view never showed: \(text)")

            // A switch slides to its loaded value, so take the picture once it has stood still for half a second.
            // The part is looked up each time, because a page grows while it loads.
            var representation = try bitmap(of: view, in: part(view))
            var unchanged = 0
            let deadline = ContinuousClock.now + .seconds(10)
            while unchanged < 5, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                view.layoutSubtreeIfNeeded()
                let next = try bitmap(of: view, in: part(view))
                unchanged = next.tiffRepresentation == representation.tiffRepresentation ? unchanged + 1 : 0
                representation = next
            }
            let image = NSImage(size: representation.size)
            image.addRepresentation(representation)
            return image
        }
    }

    /// Compares a picture with the stored one, or stores it when pictures are being recorded.
    static func assert(
        _ image: NSImage, named name: String, testName: String,
        fileID: StaticString = #fileID, file: StaticString = #filePath, line: UInt = #line, column: UInt = #column
    ) {
        assertSnapshot(
            of: image,
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: name,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil,
            fileID: fileID, file: file, testName: String(testName.prefix { $0 != "(" }), line: line, column: column
        )
    }

    /// Keeps the view in a window that is never shown for as long as `body` runs.
    static func host<Result>(
        _ controller: NSViewController, size: CGSize, _ body: (NSView) async throws -> Result
    ) async throws -> Result {
        _ = enableAccessibility
        let window = ActiveWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        // Otherwise the picture has the colours of the screen of this Mac.
        window.colorSpace = .sRGB
        // The window takes the size of its view.
        let ownSize = controller.view.fittingSize
        controller.view.setFrameSize(ownSize == .zero ? size : ownSize)
        window.contentViewController = controller
        defer {
            window.contentViewController = nil
            window.close()
        }
        return try await body(controller.view)
    }

    /// Whether the view shows a text, or does so within the time given.
    ///
    /// The wait has to suspend. A nested run loop in a synchronous test never
    /// drains the main queue, so data that `.task` awaits would not arrive.
    static func waits(for text: String, in view: NSView, limit: Duration = .seconds(10)) async throws -> Bool {
        let deadline = ContinuousClock.now + limit
        while true {
            view.layoutSubtreeIfNeeded()
            if shows(text, in: view) { return true }
            if ContinuousClock.now >= deadline { return false }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private static func bitmap(of view: NSView, in part: NSRect) throws -> NSBitmapImageRep {
        let representation = try #require(view.bitmapImageRepForCachingDisplay(in: part))
        view.cacheDisplay(in: part, to: representation)
        return representation
    }

    private static func shows(_ text: String, in view: NSView) -> Bool {
        var queue: [AnyObject] = [view]
        var visited = Set<ObjectIdentifier>()
        while let current = queue.popLast() {
            guard visited.insert(ObjectIdentifier(current)).inserted else { continue }
            if let view = current as? NSView { queue.append(contentsOf: view.subviews) }
            // SwiftUI nodes implement the AppKit selectors without declaring NSAccessibilityProtocol.
            if let node = current as? NSObject {
                for selector in [
                    #selector(NSAccessibilityProtocol.accessibilityLabel),
                    #selector(NSAccessibilityProtocol.accessibilityValue)
                ] where node.responds(to: selector) {
                    let value = node.perform(selector)?.takeUnretainedValue()
                    let shown = (value as? NSAttributedString)?.string ?? (value as? String)
                    if shown?.contains(text) == true { return true }
                }
            }
            if let children = current.accessibilityChildren?() {
                queue.append(contentsOf: children.map { $0 as AnyObject })
            }
        }
        return false
    }
}
#endif
