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
import BrevDesign
@testable import BrevMail
import BrevThemes
import SwiftUI
import Testing

@Suite("Scroll edge blur reduction retry", .serialized)
struct MailScrollEdgeBlurRetryStateTests {
    @Test("header blur covers the full band while pane and bottom blurs orient their fade masks")
    @MainActor
    func headerBlurDoesNotFadeBehindControls() throws {
        let view = MailScrollEdgeBlurView()
        #expect(view.isHidden)
        let effect = try #require(view.subviews.first as? NSVisualEffectView)
        let bottomFadeMask = try #require(effect.maskImage)
        #expect(try Self.maskAlpha(in: bottomFadeMask, atTop: true) > 0.9)
        #expect(try Self.maskAlpha(in: bottomFadeMask, atTop: false) < 0.1)

        view.setFadesAtBottom(false)
        #expect(effect.maskImage == nil)
        #expect(effect.blendingMode == .withinWindow)
        #expect(view.hitTest(.zero) == nil)

        view.setFade(.top)
        let topFadeMask = try #require(effect.maskImage)
        #expect(try Self.maskAlpha(in: topFadeMask, atTop: true) < 0.1)
        #expect(try Self.maskAlpha(in: topFadeMask, atTop: false) > 0.9)

        view.setFadesAtBottom(true)
        let restoredMask = try #require(effect.maskImage)
        view.setFadesAtBottom(true)
        #expect(effect.maskImage === restoredMask)
    }

    @Test("a missing backdrop is retried a bounded number of times")
    func missingBackdropIsRetriedBoundedly() {
        var state = MailScrollEdgeBlurRetryState()

        var retries = 0
        while state.noteAttemptFailed() {
            retries += 1
            #expect(retries < MailScrollEdgeBlurRetryState.maxAttempts)
        }
        #expect(retries == MailScrollEdgeBlurRetryState.maxAttempts - 1)
        let allowedPastBudget = state.noteAttemptFailed()
        #expect(!allowedPastBudget)
    }

    @Test("a fresh reduction trigger restores the retry budget")
    func freshTriggerRestoresRetryBudget() {
        var state = MailScrollEdgeBlurRetryState()

        while state.noteAttemptFailed() {}
        let allowedWhenExhausted = state.noteAttemptFailed()
        #expect(!allowedWhenExhausted)

        state.reset()
        let allowedAfterReset = state.noteAttemptFailed()
        #expect(allowedAfterReset)
    }

    @Test("toolbar scroll-under band stays luminance-neutral over a translucent pane on a white backdrop")
    @MainActor
    func toolbarScrollUnderStaysLuminanceNeutralOnWhiteBackdrop() async throws {
        let suiteName = "MailScrollEdgeBlur-White-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        WindowAppearancePreferences(
            mode: .subtle,
            scope: .allWindows,
            surfaceOpacity: 0.32,
            sidebarOpacity: 0.13
        ).save(to: defaults)

        let scene = VStack(spacing: 0) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .mailToolbarScrollUnder()
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: 52)
        }
        .frame(width: 400, height: 260)
        .brevMailPaneSurface(.messageList)
        .brevTheme(.brevMonoGrey)
        .background(Color.white)
        .brevPreferenceStore(defaults)

        let host = NSHostingView(rootView: scene)
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 260)
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }

        for _ in 0 ..< 20 {
            window.layoutIfNeeded()
            Self.flushRunLoopOnce()
            try? await Task.sleep(for: .milliseconds(20))
        }

        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)

        let topBand = try #require(
            bitmap.colorAt(x: bitmap.pixelsWide / 2, y: 16)?.usingColorSpace(.sRGB)
        )
        let paneBody = try #require(
            bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB)
        )
        let delta = abs(topBand.redComponent - paneBody.redComponent)
            + abs(topBand.greenComponent - paneBody.greenComponent)
            + abs(topBand.blueComponent - paneBody.blueComponent)
        #expect(delta < 0.08, "top=\(topBand) body=\(paneBody) delta=\(delta)")

        if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            _ = try #require(Self.firstView(of: MailScrollEdgeBlurView.self, in: host))
        }
    }

    @MainActor
    private static func firstView<T: NSView>(of type: T.Type, in root: NSView?) -> T? {
        guard let root else { return nil }
        if let match = root as? T { return match }
        for subview in root.subviews {
            if let found = firstView(of: type, in: subview) {
                return found
            }
        }
        return nil
    }

    @MainActor
    private static func maskAlpha(in image: NSImage, atTop: Bool) throws -> CGFloat {
        let width = max(1, Int(image.size.width))
        let height = max(2, Int(image.size.height))
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        let sampleY = atTop ? 1 : height - 2
        return try #require(rep.colorAt(x: 0, y: sampleY)).alphaComponent
    }

    @MainActor
    private static func flushRunLoopOnce() {
        RunLoop.main.run(mode: .default, before: .distantPast)
    }
}
#endif
