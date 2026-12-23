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
import Testing

/// Pictures of settings views that load their data in `.task`.
@MainActor
enum LoadedSettingsImage {
    // SwiftPM hosts its own NSApplication, without an accessibility client.
    // SwiftUI exposes its nodes only when one is expected.
    private static let enableAccessibility: Void = NSApplication.shared.accessibilitySetValue(
        true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    )

    /// Hosts the view in a window that is never shown and captures it once it shows `text`.
    ///
    /// The wait has to suspend. A nested run loop in a synchronous test never
    /// drains the main queue, so data that `.task` awaits would not arrive.
    static func capture(_ host: NSViewController, size: CGSize, showing text: String) async throws -> NSImage {
        _ = enableAccessibility
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        defer {
            window.contentViewController = nil
            window.close()
        }
        let view = host.view
        view.frame = NSRect(origin: .zero, size: size)
        let deadline = ContinuousClock.now + .seconds(10)
        var isLoaded = false
        while !isLoaded {
            view.layoutSubtreeIfNeeded()
            isLoaded = shows(text, in: view)
            if isLoaded || ContinuousClock.now >= deadline { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(isLoaded, "The view never showed: \(text)")

        // A switch slides to its loaded value, so take the picture once it has stood still for half a second.
        var representation = try bitmap(of: view)
        var unchanged = 0
        while unchanged < 5, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            view.layoutSubtreeIfNeeded()
            let next = try bitmap(of: view)
            unchanged = next.tiffRepresentation == representation.tiffRepresentation ? unchanged + 1 : 0
            representation = next
        }
        let image = NSImage(size: size)
        image.addRepresentation(representation)
        return image
    }

    private static func bitmap(of view: NSView) throws -> NSBitmapImageRep {
        let representation = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: representation)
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
