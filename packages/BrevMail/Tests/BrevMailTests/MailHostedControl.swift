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
import Foundation
import Testing

/// Queries and activates native controls in a window hosted by a SwiftPM test.
@MainActor
struct MailHostedControl {
    private let object: AnyObject

    var frame: CGRect { object.accessibilityFrame?() ?? .zero }

    func press() -> Bool { object.accessibilityPerformPress?() ?? false }

    // SwiftPM hosts its own NSApplication, without an XCTest UI automation client.
    // Enable the accessibility tree in this test process so SwiftUI exposes its nodes.
    private static let enableAccessibility: Void = NSApplication.shared.accessibilitySetValue(
        true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    )

    static func element(
        in window: NSWindow,
        containing text: String,
        role: NSAccessibility.Role? = nil,
        timeout: Duration = .seconds(5)
    ) async throws -> Self {
        _ = enableAccessibility
        let deadline = ContinuousClock.now + timeout
        var match: Self?
        while true {
            window.layoutIfNeeded()
            match = find(in: window.contentView, containing: text, role: role)
            if let match { return match }
            if ContinuousClock.now >= deadline { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        return try #require(match, "Missing accessible content: \(text)")
    }

    private static func find(in view: NSView?, containing text: String, role: NSAccessibility.Role?) -> Self? {
        guard let view else { return nil }
        var queue: [AnyObject] = [view]
        var visited = Set<ObjectIdentifier>()
        while let current = queue.popLast() {
            guard visited.insert(ObjectIdentifier(current)).inserted else { continue }
            if let view = current as? NSView { queue.append(contentsOf: view.subviews) }
            // SwiftUI nodes implement the AppKit selectors without declaring NSAccessibilityProtocol.
            if let node = current as? NSObject, role == nil || role == current.accessibilityRole?() {
                for selector in [
                    #selector(NSAccessibilityProtocol.accessibilityLabel),
                    #selector(NSAccessibilityProtocol.accessibilityTitle),
                    #selector(NSAccessibilityProtocol.accessibilityValue)
                ] where node.responds(to: selector) {
                    // Some SwiftUI nodes return an attributed string even for AXTitle.
                    let value = node.perform(selector)?.takeUnretainedValue()
                    let label = (value as? NSAttributedString)?.string ?? (value as? String)
                    if label?.localizedCaseInsensitiveContains(text) == true { return Self(object: current) }
                }
            }
            if let children = current.accessibilityChildren?() {
                queue.append(contentsOf: children.map { $0 as AnyObject })
            }
        }
        return nil
    }
}
#endif
